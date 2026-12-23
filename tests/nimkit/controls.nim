import std/[math, unittest]

import figdraw
import sigils/core
import sigils/selectors

import merenda/foundation/backrefs
import merenda/nimkit
import ./fixtures/[rendergeometry, celltargetimports]

type TextChangeSpy = ref object of Agent
  changeCount: int
  lastSender: DynamicAgent

type ControlActionSpy = ref object of Agent
  events: seq[string]
  lastSender: DynamicAgent

proc rememberTextDidChange(spy: TextChangeSpy, sender: DynamicAgent) {.slot.} =
  inc spy.changeCount
  spy.lastSender = sender

proc rememberActionDidSend(spy: ControlActionSpy, sender: DynamicAgent) {.slot.} =
  spy.events.add "signal"
  spy.lastSender = sender

suite "nimkit controls":
  test "direct cell imports retain action adapters":
    check cellRetainsInlineAdapter()

  test "copied button cells retain explicitly owned targets":
    var copied: ButtonCell
    block:
      let source = newButtonCell("Run")
      source.setTarget(
        newActionTarget(actionSelector("test.copyCell")) do(sender: DynamicAgent):
          discard
      )
      copied = source.copyButtonCell()
    check not copied.retainedTarget().isNil

  test "back references accept responder and dynamic agent and clear safely":
    var link: BackRef[Responder]
    block:
      let responder = newResponder()
      link{} = responder
      check link{} == responder
      let dynamic = DynamicAgent(responder)
      link{} = dynamic
      check link{} == responder
      expect ValueError:
        link{} = DynamicAgent()
      check link{} == responder
      link{} = nil
      check link.isNil
      link{} = responder
      var empty: Responder
      link{} = empty
      check link.isNil
      link{} = responder
    check link.isNil
    link{} = DynamicAgent(nil)
    check link.isNil

  test "rejecting an unsupported target preserves the existing target":
    let
      button = newButton("Run")
      target = newResponder()
    button.target = target
    expect ValueError:
      button.target = DynamicAgent()
    check button.target() == DynamicAgent(target)

  test "clearing a target during its callback is safe":
    let
      button = newButton("Run")
      action = actionSelector("test.clearDuringAction")
    var calls = 0
    button.target = newActionTarget(action) do(sender: DynamicAgent):
      inc calls
      Button(sender).target = nil
    button.action = action
    check button.sendAction()
    check calls == 1
    check button.target().isNil

  test "action cells retain directly assigned closure targets":
    let
      cell = newActionCell()
      action = actionSelector("test.cellClosure")
    var link: BackRef[Responder]
    block:
      cell.setTarget(
        newActionTarget(action) do(sender: DynamicAgent):
          discard sender
      )
      link.target = Responder(cell.target())
      check not link.isNil
    cell.setTarget(nil)
    check link.isNil

  test "control and its action cell do not retain a responder target":
    let button = newButton("Run")
    block:
      let target = newResponder()
      button.target = target
      check button.target() == DynamicAgent(target)
      check ActionCell(button.cell()).target() == DynamicAgent(target)
    check button.target().isNil
    check ActionCell(button.cell()).target().isNil

  test "explicitly upcast closure targets are non-owning":
    let button = newButton("Run")
    block:
      let target = newActionTarget(actionSelector("test.upcast")) do(
        sender: DynamicAgent
      ):
        discard sender
      button.target = Responder(target)
      check not button.target().isNil
    check button.target().isNil

  test "action handler is retained until the target is replaced":
    let
      button = newButton("Run")
      action = actionSelector("test.handler")
    var calls = 0
    var previous: BackRef[Responder]
    block:
      button.target = newActionTarget(action) do(sender: DynamicAgent):
        check sender == DynamicAgent(button)
        inc calls
      button.action = action
      previous.target = Responder(button.target())
    check button.action() == action
    check button.sendAction()
    check calls == 1
    button.target = DynamicAgent(nil)
    check previous.isNil

  test "styled button captions measure and render without changing their title":
    let button = newButton("Save changes", frame = rect(10, 10, 240, 60))
    button.appearance = initAppearance(initPunchTheme())
    let originalSize = button.intrinsicContentSize()
    let normal = buildRenders(button)[DefaultDrawLevel]
    check "SAVE CHANGES\n" == normal.renderedText()
    check button.title == "Save changes"
    check button.accessibilityLabel() == "Save changes"
    button.title = "SAVE CHANGES"
    check button.intrinsicContentSize() == originalSize
    button.title = "Save changes"
    button.highlighted = true
    let pressed = buildRenders(button)[DefaultDrawLevel]
    var
      normalFace, pressedFace: Rect
      normalText, pressedText: Rect
      foundNormalFace, foundPressedFace: bool
    for node in normal.resolvedNodes():
      if node.kind == nkRectangle and node.fill == fill(parseHtmlColor("#ffffff")):
        normalFace = node.screenBox
        foundNormalFace = true
      if node.kind == nkText:
        normalText = node.screenBox
    for node in pressed.resolvedNodes():
      if node.kind == nkRectangle and node.stroke.weight == 3 and
          node.stroke.fill == fill(parseHtmlColor("#111111")):
        pressedFace = node.screenBox
        foundPressedFace = true
      if node.kind == nkText:
        pressedText = node.screenBox
    check foundNormalFace
    check foundPressedFace
    check pressedFace.x - normalFace.x == 4
    check pressedFace.y - normalFace.y == 4
    check pressedText.x - normalText.x == 4
    check pressedText.y - normalText.y == 4
    check button.intrinsicContentSize() == originalSize

  test "toggle buttons render their cell state after keyboard focus moves away":
    let
      window = newWindow("Toggle rendering", frame = rect(0, 0, 240, 100))
      root = newView(frame = rect(0, 0, 240, 100))
      button = newButton(".*", frame = rect(10, 10, 28, 28))
      field = newTextField(frame = rect(60, 10, 140, 28))
      offColor = color(0.1, 0.2, 0.3, 1)
      onColor = color(0.7, 0.1, 0.2, 1)
    defer:
      window.close()
    var appearance = initAppearance()
    appearance[srButton, StyleChrome] = styleKeyword(DefaultChromeName)
    appearance[srButton, StyleFill] = fill(offColor)
    appearance.setStyle(
      initStyleSelector(srButton, {ssSelected}), StyleFill, fill(onColor)
    )
    button.buttonType = btToggle
    root.appearance = appearance
    root.addSubview(button)
    root.addSubview(field)
    window.setContentView(root)
    for state in [bsOff, bsOn, bsOff]:
      if button.state != state:
        require window.clickAt(button.pointToWindow(initPoint(14, 14)))
      require window.makeFirstResponder(field)
      check button.state == state
      var foundFace = false
      let expected = if state == bsOn: onColor else: offColor
      for node in window.buildRenders()[DefaultDrawLevel].resolvedNodes():
        if node.kind == nkRectangle and node.fill == fill(expected):
          foundFace = true
      check foundFace

  test "button vector icons render independently of the title font and copy with cells":
    let button = newButton("Expand", frame = rect(0, 0, 28, 28))
    button.addStyleClass(ToolbarButtonStyleClass)
    button.icon = newSvgMtsdfResource(
      """<svg width="16" height="16" viewBox="0 0 16 16"><path d="M3 6 L8 11 L13 6 L11 4 L8 7 L5 4 Z"/></svg>"""
    )
    check button.accessibilityLabel() == "Expand"
    check button.buttonCell().copyButtonCell().icon.len == button.icon.len
    var iconCount = 0
    for node in buildRenders(button)[DefaultDrawLevel].resolvedNodes():
      if node.kind == nkMtsdfImage:
        inc iconCount
        check node.screenBox.w > 0
        check node.screenBox.h > 0
        check node.screenBox.x >= 0
        check node.screenBox.y >= 0
        check node.screenBox.x + node.screenBox.w <= 28
        check node.screenBox.y + node.screenBox.h <= 28
      check node.kind != nkText
    check iconCount > 0

  test "switch and slider focus rings follow the active theme":
    let
      root = newView(frame = rect(0, 0, 240, 100))
      switchButton = newSwitchButton(true, frame = rect(16, 16, 54, 30))
      # No active track: its border can deliberately share the focus-ring tint.
      slider = newSlider(0.0, 1.0, 0.0, frame = rect(16, 58, 180, 26))

    root.addSubview(switchButton)
    root.addSubview(slider)

    for focusColor in [color(0.7, 0.1, 0.3, 0.6), color(0.1, 0.6, 0.7, 0.8)]:
      var appearance = initAppearance()
      appearance[srSwitch, StyleFocusRingColor] = focusColor
      appearance[srSlider, StyleFocusRingColor] = focusColor
      root.appearance = appearance
      for control in [Control(switchButton), Control(slider)]:
        for focused in [true, false]:
          control.focusVisible = focused
          var ringFound = false
          for node in buildRenders(control)[DefaultDrawLevel].nodes:
            if node.kind == nkRectangle and node.stroke.weight > 0 and
                node.stroke.fill.kind == flColor and
                node.stroke.fill.color == focusColor.rgba:
              ringFound = true
          check ringFound == focused

  test "checkbox focus rings surround the indicator in every theme":
    let checkbox = newCheckBox("Enabled", frame = rect(0, 0, 140, 24))
    for themeName in [
      "aqua", "banner", "macos", "macos-dark", "darkbsd", "peachy", "seafoam",
      "seafoam-dark", "synthwave83", "windows11", "windows11-dark", "gtk4", "gtk4-dark",
    ]:
      let appearance = initAppearance(initThemeByName(themeName))
      checkbox.appearance = appearance
      let outerRingSize = checkbox.sizeThatFits()
      var innerRingAppearance = appearance
      innerRingAppearance[srCheckBox, StyleFocusRingInset] = 2.0
      checkbox.appearance = innerRingAppearance
      checkpoint themeName & " focus ring must not enlarge the checkbox"
      check checkbox.sizeThatFits() == outerRingSize
      checkbox.appearance = appearance
      for state in [bsOff, bsOn, bsMixed]:
        checkbox.state = state
        for focused in [true, false]:
          checkbox.focusVisible = focused
          var states: set[WidgetState]
          if state != bsOff:
            states.incl ssSelected
          if focused:
            states.incl ssFocused
          let
            style = checkbox.appearance.resolveChoiceButtonStyle(
              controlStyle(srCheckBox, states)
            )
            indicator = style.choiceIndicatorRect(checkbox.bounds)
          for drawCell in [false, true]:
            checkpoint themeName & " " & $state & " focused=" & $focused & " cell=" &
              $drawCell
            var list: RenderList
            if drawCell:
              let context = initDrawContext()
              context.beginDraw(
                FigIdx(-1),
                FigIdx(-1),
                initPoint(0, 0),
                checkbox.bounds,
                checkbox.bounds,
                checkbox.appearance,
              )
              context.drawChoiceButtonCell(
                checkbox.buttonCell(), checkbox, checkbox.bounds, focused
              )
              list = context.renderList
            else:
              list = buildRenders(checkbox)[DefaultDrawLevel]
            let nodes = list.resolvedNodes()
            var ringCount = 0
            for node in nodes:
              if node.kind != nkRectangle or node.stroke.weight <= 0 or
                  node.stroke.fill != fill(style.indicator.focusRingColor):
                continue
              inc ringCount
              let
                ring = node.screenBox
                width = node.stroke.weight
              check node.fill == fill(color(0, 0, 0, 0))
              check ring.x + width <= indicator.minX
              check ring.y + width <= indicator.minY
              check ring.x + ring.w - width >= indicator.maxX
              check ring.y + ring.h - width >= indicator.maxY
              var parent = node.parent
              while parent != FigIdx(-1):
                let ancestor = nodes[parent.int]
                if NfClipContent in ancestor.flags or NfRectMaskContent in ancestor.flags:
                  let clip = ancestor.screenBox
                  check ring.x >= clip.x
                  check ring.y >= clip.y
                  check ring.x + ring.w <= clip.x + clip.w
                  check ring.y + ring.h <= clip.y + clip.h
                parent = ancestor.parent
            check ringCount == ord(focused)

  test "cell editing action flag is a field-backed protocol property":
    let cell = newCell()

    check cell.conformsTo(CellEditingProtocol)
    check not cell.sendsActionOnEndEditing()
    cell.sendsActionOnEndEditing = true
    check cell.sendsActionOnEndEditing()

  test "controls retain lazily-created action cells":
    let control = Control()

    initControlFields(control)
    control.setCell(nil)
    let cell = control.cell()

    check not cell.isNil
    check cell of ActionCell
    check control.cell() == cell

  test "control activation feedback restarts and cancels one shared pulse":
    let
      window = newWindow("Control feedback", frame = rect(0, 0, 120, 80))
      root = newView(frame = rect(0, 0, 120, 80))
      control = Control()

    initControlFields(control, frame = rect(10, 10, 60, 24))
    root.addSubview(control)
    window.setContentView(root)

    try:
      check control.conformsTo(ControlActivationFeedbackProtocol)
      control.pulseActivationFeedback()
      check control.cell().isHighlighted()
      check window.animationScheduler().animationCount == 1

      control.pulseActivationFeedback()
      check control.cell().isHighlighted()
      check window.animationScheduler().animationCount == 1

      control.cancelActivationFeedback()
      check not control.cell().isHighlighted()
      check window.animationScheduler().animationCount == 0

      control.pulseActivationFeedback()
      check window.animationScheduler().tick(120.ms) == 1
      check not control.cell().isHighlighted()
    finally:
      window.animationScheduler().clearAnimations()
      window.stopAnimationClock()

  test "button core methods are selector-backed and protocol visible":
    let button = newButton("Original", frame = rect(0, 0, 120, 36))

    check button.conformsTo(ButtonProtocol)
    let swizzledTitle: DynamicMethod = proc(
        self: DynamicAgent, invocation: var Invocation
    ) =
      check Button(self) == button
      invocation.setResult("Swizzled")
    button.replaceMethod(title(), swizzledTitle)
    check button.title == "Swizzled"

  test "button click sends selector action to closure target":
    let
      root = newView(frame = rect(0, 0, 240, 180))
      label = newTextField("Ready", frame = rect(16, 16, 180, 32))
      button = newButton("Click", frame = rect(16, 64, 120, 36))
      action = actionSelector("clickedAction")

    proc onClicked(sender: DynamicAgent) =
      check sender == DynamicAgent(button)
      label.text = "Clicked"

    let target = newActionTarget(action, onClicked)

    button.target = target
    button.action = action
    root.addSubview(label)
    root.addSubview(button)

    check root.hitTest(initPoint(24, 72)) == button
    check root.clickAt(initPoint(24, 72))
    check label.stringValue == "Clicked"

  test "button properties are forwarded through its button cell":
    let button = newButton("Original", frame = rect(0, 0, 120, 36))
    let cell = button.buttonCell()

    check not cell.isNil
    check button.cell() == Cell(cell)
    check cell.title == "Original"
    check button.enabled

    button.enabled = false
    check not button.enabled
    button.enabled = true

    button.title = "Forwarded"
    check cell.title == "Forwarded"

    cell.state = bsOn
    check button.state == bsOn

    button.buttonType = btCheckBox
    check cell.buttonType == btCheckBox

  test "text fields emit explicit change signals":
    let
      field = newTextField("Value", frame = rect(0, 0, 120, 24))
      spy = TextChangeSpy()

    field.connect(textDidChange, spy, rememberTextDidChange)

    field.text = "Changed"
    check spy.changeCount == 1
    check spy.lastSender == DynamicAgent(field)

    field.text = "Changed"
    check spy.changeCount == 1

  test "button mouse tracking cancels click when released outside":
    let
      window = newWindow("Button tracking", frame = rect(0, 0, 240, 180))
      root = newView(frame = rect(0, 0, 240, 180))
      button = newButton("Click", frame = rect(16, 64, 120, 36))
      action = actionSelector("trackedClick")

    var actionCount = 0

    proc onClicked(sender: DynamicAgent) =
      check sender == DynamicAgent(button)
      inc actionCount

    let target = newActionTarget(action, onClicked)

    button.target = target
    button.action = action
    root.addSubview(button)
    window.setContentView(root)

    check window.mouseDownAt(initPoint(24, 72))
    check button.isHighlighted
    check window.mouseDraggedAt(initPoint(200, 150))
    check not button.isHighlighted
    check window.mouseUpAt(initPoint(200, 150))
    check actionCount == 0

    check window.mouseDownAt(initPoint(24, 72))
    check window.mouseDraggedAt(initPoint(200, 150))
    check window.mouseDraggedAt(initPoint(24, 72))
    check button.isHighlighted
    check window.mouseUpAt(initPoint(24, 72))
    check actionCount == 1

  test "button hover state follows mouse movement":
    let
      window = newWindow("Button hover", frame = rect(0, 0, 240, 180))
      root = newView(frame = rect(0, 0, 240, 180))
      button = newButton("Hover", frame = rect(16, 64, 120, 36))

    window.animationScheduler().clearAnimations()
    window.stopAnimationClock()

    try:
      root.addSubview(button)
      window.setContentView(root)

      check not button.hovered
      check not button.isHighlighted
      check button.hoverProgress == 0.0'f32
      check window.mouseMovedAt(initPoint(24, 72))
      check button.hovered
      check ssHovered in button.widgetStateSet()
      check not button.isHighlighted
      check button.hoverProgress == 0.0'f32
      check window.animationScheduler().animationCount == 1

      check window.animationScheduler().tick(60.ms) == 1
      check button.hoverProgress > 0.0'f32
      check button.hoverProgress < 1.0'f32
      check window.animationScheduler().tick(60.ms) == 1
      check button.hoverProgress == 1.0'f32
      check window.animationScheduler().animationCount == 0

      check window.mouseMovedAt(initPoint(200, 150))
      check not button.hovered
      check ssHovered notin button.widgetStateSet()
      check not button.isHighlighted
      check window.animationScheduler().animationCount == 1
      check window.animationScheduler().tick(120.ms) == 1
      check button.hoverProgress == 0.0'f32
    finally:
      window.animationScheduler().clearAnimations()
      window.stopAnimationClock()

  test "slider clamps, steps, and sends actions while tracking":
    let slider = newSlider(0.0, 100.0, 25.0, frame = rect(10, 10, 200, 24))
    slider.stepValue = 10.0

    check slider.value == 30.0
    slider.value = 104.0
    check slider.value == 100.0
    slider.value = -4.0
    check slider.value == 0.0

    let
      window = newWindow("Slider tracking", frame = rect(0, 0, 240, 80))
      root = newView(frame = rect(0, 0, 240, 80))
      action = actionSelector("sliderAction")
      spy = ControlActionSpy()

    var actionCount = 0
    proc onSlide(sender: DynamicAgent) =
      check sender == DynamicAgent(slider)
      spy.events.add "target"
      inc actionCount

    slider.connect(actionDidSend, spy, rememberActionDidSend)
    slider.target = newActionTarget(action, onSlide)
    slider.action = action
    root.addSubview(slider)
    window.setContentView(root)

    check window.mouseDownAt(initPoint(120, 22))
    check slider.cell().isHighlighted()
    check actionCount > 0
    check spy.events == @["target", "signal"]
    check spy.lastSender == DynamicAgent(slider)

    let previousCount = actionCount
    check window.mouseDraggedAt(initPoint(200, 22))
    check slider.value >= 90.0
    check actionCount > previousCount
    check spy.events[spy.events.len - 2] == "target"
    check spy.events[spy.events.len - 1] == "signal"

    check window.mouseUpAt(initPoint(200, 22))
    check not slider.cell().isHighlighted()

  test "stepper clamps, wraps, formats values, and dispatches actions":
    let
      stepper = newStepper(0.0, 10.0, 4.0, increment = 2.0)
      action = actionSelector("stepperAction")
      spy = ControlActionSpy()

    stepper.appearance = initAppearance(initAquaTheme())
    var actionCount = 0
    proc onStep(sender: DynamicAgent) =
      check sender == DynamicAgent(stepper)
      spy.events.add "target"
      inc actionCount

    stepper.connect(actionDidSend, spy, rememberActionDidSend)
    stepper.target = newActionTarget(action, onStep)
    stepper.action = action

    check stepper.value == 4.0
    check stepper.intrinsicContentSize().width == 52.0
    check stepper.intrinsicContentSize().height == 23.0
    check stepper.incrementValue()
    check stepper.value == 6.0
    check actionCount == 1
    check spy.events == @["target", "signal"]
    check spy.lastSender == DynamicAgent(stepper)

    check stepper.decrementValue()
    check stepper.value == 4.0
    stepper.value = 99.0
    check stepper.value == 10.0
    check not stepper.incrementValue()
    check actionCount == 2

    stepper.wraps = true
    check stepper.incrementValue()
    check stepper.value == 0.0
    check stepper.decrementValue()
    check stepper.value == 10.0

    stepper.valueFormatter = proc(value: float32): string =
      $int(value) & " units"
    check stepper.formattedValue == "10 units"
    check stepper.accessibilityValue() == "10 units"

    stepper.increment = -1.0
    check stepper.increment == 0.0
    check not stepper.incrementValue()

  test "stepper mouse and keyboard tracking maintains repeat state":
    let
      window = newWindow("Stepper tracking", frame = rect(0, 0, 120, 80))
      root = newView(frame = rect(0, 0, 120, 80))
      stepper =
        newStepper(0.0, 10.0, 4.0, increment = 2.0, frame = rect(10, 10, 52, 23))
      action = actionSelector("stepperTrackingAction")

    var actionCount = 0
    proc onStep(sender: DynamicAgent) =
      check sender == DynamicAgent(stepper)
      inc actionCount

    stepper.target = newActionTarget(action, onStep)
    stepper.action = action
    root.addSubview(stepper)
    window.setContentView(root)

    check stepper.partAtPoint(initPoint(13.0, 11.0)) == spIncrement
    check stepper.partAtPoint(initPoint(39.0, 11.0)) == spDecrement

    check window.mouseDownAt(initPoint(23, 21), timestamp = 10.0)
    check stepper.value == 6.0
    check stepper.pressedPart == spIncrement
    check stepper.repeatPart == spIncrement
    check stepper.repeatActive()
    check stepper.repeatCount == 1
    check stepper.repeatStartedAt == 10.0
    check actionCount == 1

    check window.mouseTrackingTickAt(initPoint(23, 21), timestamp = 10.2)
    check stepper.value == 6.0
    check stepper.repeatCount == 1
    check actionCount == 1

    check window.mouseTrackingTickAt(initPoint(23, 21), timestamp = 10.36)
    check stepper.value == 8.0
    check stepper.repeatCount == 2
    check stepper.lastRepeatAt == 10.36
    check actionCount == 2

    check window.mouseDraggedAt(initPoint(80, 70), timestamp = 10.4)
    check stepper.pressedPart == spNone
    check window.mouseTrackingTickAt(initPoint(80, 70), timestamp = 10.5)
    check stepper.value == 8.0
    check stepper.repeatCount == 2
    check actionCount == 2

    check window.mouseDraggedAt(initPoint(23, 21), timestamp = 10.6)
    check stepper.pressedPart == spIncrement
    check window.mouseTrackingTickAt(initPoint(23, 21), timestamp = 10.6)
    check stepper.value == 10.0
    check stepper.repeatCount == 3
    check stepper.lastRepeatAt == 10.6
    check actionCount == 3

    check window.mouseUpAt(initPoint(23, 21), timestamp = 11.0)
    check stepper.pressedPart == spNone
    check stepper.repeatPart == spNone
    check not stepper.repeatActive()
    check stepper.repeatCount == 3

    check window.makeFirstResponder(stepper)
    check window.dispatchKeyDown(KeyEvent(key: keyArrowDown))
    check stepper.value == 8.0
    check stepper.pressedPart == spDecrement
    check window.dispatchKeyDown(KeyEvent(key: keyArrowUp))
    check stepper.value == 10.0
    check stepper.pressedPart == spIncrement
    check window.animationScheduler().animationCount == 1
    check window.animationScheduler().tick(120.ms) == 1
    check stepper.pressedPart == spNone

    check window.dispatchKeyDown(KeyEvent(text: "-", key: keyMinus))
    check stepper.value == 8.0
    check stepper.pressedPart == spDecrement
    check window.animationScheduler().tick(120.ms) == 1
    check stepper.pressedPart == spNone

    check window.dispatchKeyDown(KeyEvent(text: "+", key: keyAdd))
    check stepper.value == 10.0
    check stepper.pressedPart == spIncrement
    check window.animationScheduler().tick(120.ms) == 1
    check stepper.pressedPart == spNone
    window.stopAnimationClock()

    check not window.mouseDownAt(initPoint(23, 21), timestamp = 12.0)
    check not stepper.repeatActive()

  test "progress indicator clamps values and exposes display state":
    let indicator = newProgressIndicator(0.0, 100.0, 25.0)

    check indicator.conformsTo(ProgressProtocol)
    check indicator.progressIndicatorCell() == ProgressIndicatorCell(indicator.cell())
    check indicator.value == 25.0

    let swizzledValue: DynamicMethod = proc(
        self: DynamicAgent, invocation: var Invocation
    ) =
      check ProgressIndicator(self).conformsTo(ProgressProtocol)
      invocation.setResult(42.0'f32)

    let protocolProbe = newProgressIndicator(0.0, 100.0, 25.0)
    protocolProbe.replaceMethod(value(), swizzledValue)
    check protocolProbe.value == 42.0

    indicator.value = 140.0
    check indicator.value == 100.0
    indicator.value = -20.0
    check indicator.value == 0.0

    indicator.incrementBy(12.5)
    check indicator.value == 12.5
    indicator.minValue = 20.0
    check indicator.value == 20.0

    check not indicator.indeterminate
    indicator.indeterminate = true
    check indicator.indeterminate
    check indicator.accessibilityRole() == arProgressIndicator
    check indicator.accessibilityValue() == "indeterminate"

    check not indicator.animating
    indicator.startAnimation()
    check indicator.animating
    check ssActive in indicator.widgetStateSet()
    indicator.stepAnimation(0.25)
    check indicator.animationPhase == 0.25
    indicator.stopAnimation()
    check not indicator.animating
    check ssActive notin indicator.widgetStateSet()

    indicator.progressIndicatorStyle = pisSpinning
    check indicator.intrinsicContentSize().width ==
      indicator.intrinsicContentSize().height

  test "the brightest spinner dot advances clockwise":
    let indicator = newProgressIndicator(frame = rect(0, 0, 24, 24))
    indicator.progressIndicatorStyle = pisSpinning
    indicator.startAnimation()

    proc brightestDot(): Point =
      var alpha = 0'u8
      for node in buildRenders(indicator)[DefaultDrawLevel].resolvedNodes():
        if node.kind == nkDrawable and node.fill.color.a > alpha:
          alpha = node.fill.color.a
          let box = node.screenBox
          result = initPoint(box.x + box.w / 2 - 12, box.y + box.h / 2 - 12)

    let before = brightestDot()
    indicator.stepAnimation(0.25)
    let after = brightestDot()
    # Screen coordinates grow downward, so a clockwise turn has positive cross product.
    check before.x * after.y - before.y * after.x > 0

  test "ring progress draws a clockwise arc from 12 o'clock over its track":
    # Wider than tall: the ring is a 16pt square centred in the bounds. It is
    # never animated, so this also covers drawing while stopped.
    let indicator = newProgressIndicator(value = 0.25, frame = rect(0, 0, 30, 16))
    indicator.progressIndicatorStyle = pisRing
    check indicator.intrinsicContentSize().width ==
      indicator.intrinsicContentSize().height

    proc drawnRing(): tuple[tracks: int, arcs: seq[(Fig, DrawableOp)]] =
      for node in buildRenders(indicator)[DefaultDrawLevel].resolvedNodes():
        if node.kind == nkDrawable:
          for op in node.drawOps:
            if op.kind == dkCircle:
              inc result.tracks
            elif op.kind == dkArc:
              result.arcs.add (node, op)

    var ring = drawnRing()
    check ring.tracks == 1
    check ring.arcs.len == 1
    let (arcNode, arc) = ring.arcs[0]
    check arcNode.screenBox.x == 7 and arcNode.screenBox.y == 0
    check arcNode.screenBox.w == 16 and arcNode.screenBox.h == 16
    check abs(arc.startAngle + PI / 2) < 1e-5
    check abs(arc.sweepAngle - PI / 2) < 1e-5

    indicator.value = 0.75
    check abs(drawnRing().arcs[0][1].sweepAngle - 1.5 * PI) < 1e-5

    indicator.value = 0.0
    ring = drawnRing()
    check ring.tracks == 1
    check ring.arcs.len == 0

    indicator.value = 0.5
    let
      themeFill = drawnRing().arcs[0][0].drawStroke.fill
      tint = color(0.9, 0.2, 0.1, 1.0)
    indicator.progressColor = tint
    check drawnRing().arcs[0][0].drawStroke.fill == fill(tint)
    indicator.progressColor = color(0.0, 0.0, 0.0, 0.0)
    check drawnRing().arcs[0][0].drawStroke.fill == themeFill

  test "control action signal can be used without a target":
    let
      slider = newSlider(0.0, 1.0, 0.0)
      spy = ControlActionSpy()

    slider.connect(actionDidSend, spy, rememberActionDidSend)

    check not slider.sendAction()
    check spy.events == @["signal"]
    check spy.lastSender == DynamicAgent(slider)

  test "switch button toggles state and sends action signal after target":
    let
      switchButton = newSwitchButton(false, frame = rect(0, 0, 54, 30))
      action = actionSelector("switchAction")
      spy = ControlActionSpy()

    var actionCount = 0
    proc onSwitch(sender: DynamicAgent) =
      check sender == DynamicAgent(switchButton)
      spy.events.add "target"
      inc actionCount

    check switchButton.conformsTo(SwitchButtonProtocol)
    check switchButton.state == bsOff
    check not switchButton.on

    switchButton.connect(actionDidSend, spy, rememberActionDidSend)
    switchButton.target = newActionTarget(action, onSwitch)
    switchButton.action = action

    discard switchButton.send(performClick(), ActionArgs(sender: switchButton))
    check switchButton.state == bsOn
    check switchButton.on
    check actionCount == 1
    check spy.events == @["target", "signal"]
    check spy.lastSender == DynamicAgent(switchButton)

    switchButton.state = bsMixed
    check switchButton.state == bsOff
    check not switchButton.on

  test "switch button keyboard activation shows pressed feedback":
    let
      window = newWindow("Switch keyboard", frame = rect(0, 0, 180, 90))
      root = newView(frame = rect(0, 0, 180, 90))
      switchButton = newSwitchButton(false, frame = rect(16, 24, 54, 30))

    root.addSubview(switchButton)
    window.setContentView(root)

    try:
      check window.makeFirstResponder(switchButton)
      check window.dispatchKeyDown(
        KeyEvent(text: " ", key: keySpace, keyCode: keySpace.ord)
      )
      check switchButton.on
      check switchButton.highlighted
      check window.animationScheduler().animationCount == 1
      check window.animationScheduler().tick(120.ms) == 1
      check not switchButton.highlighted
    finally:
      window.animationScheduler().clearAnimations()
      window.stopAnimationClock()

  test "switch button mouse tracking cancels click when released outside":
    let
      window = newWindow("Switch tracking", frame = rect(0, 0, 180, 90))
      root = newView(frame = rect(0, 0, 180, 90))
      switchButton = newSwitchButton(false, frame = rect(16, 24, 54, 30))
      action = actionSelector("trackedSwitch")

    var actionCount = 0
    proc onSwitch(sender: DynamicAgent) =
      check sender == DynamicAgent(switchButton)
      inc actionCount

    switchButton.target = newActionTarget(action, onSwitch)
    switchButton.action = action
    root.addSubview(switchButton)
    window.setContentView(root)

    check window.mouseDownAt(initPoint(24, 32))
    check switchButton.highlighted
    check window.mouseDraggedAt(initPoint(150, 70))
    check not switchButton.highlighted
    check window.mouseUpAt(initPoint(150, 70))
    check not switchButton.on
    check actionCount == 0

    check window.mouseDownAt(initPoint(24, 32))
    check window.mouseUpAt(initPoint(24, 32))
    check switchButton.on
    check actionCount == 1

  test "toggle button cycles state during performClick":
    var actionCount = 0
    let
      button = newButton("Toggle", frame = rect(0, 0, 120, 36))
      action = actionSelector("toggleAction")

    proc onToggle(sender: DynamicAgent) =
      check sender == DynamicAgent(button)
      inc actionCount

    let target = newActionTarget(action, onToggle)

    button.buttonType = btToggle
    button.target = target
    button.action = action

    discard button.send(performClick(), ActionArgs(sender: button))
    check button.state == bsOn
    discard button.send(performClick(), ActionArgs(sender: button))
    check button.state == bsOff
    check actionCount == 2

  test "toggle button supports mixed state cycling":
    let button = newButton("Mixed", frame = rect(0, 0, 120, 36))
    button.buttonType = btToggle
    button.allowsMixedState = true

    discard button.send(performClick(), ActionArgs(sender: button))
    check button.state == bsOn
    discard button.send(performClick(), ActionArgs(sender: button))
    check button.state == bsMixed
    discard button.send(performClick(), ActionArgs(sender: button))
    check button.state == bsOff

  test "checkbox toggles state and supports mixed state":
    var actionCount = 0
    let
      checkbox = newCheckBox("Enabled", frame = rect(0, 0, 140, 24))
      action = actionSelector("checkboxAction")

    proc onToggle(sender: DynamicAgent) =
      check sender == DynamicAgent(checkbox)
      inc actionCount

    checkbox.target = newActionTarget(action, onToggle)
    checkbox.action = action
    checkbox.allowsMixedState = true

    discard checkbox.send(performClick(), ActionArgs(sender: checkbox))
    check checkbox.state == bsOn
    discard checkbox.send(performClick(), ActionArgs(sender: checkbox))
    check checkbox.state == bsMixed
    discard checkbox.send(performClick(), ActionArgs(sender: checkbox))
    check checkbox.state == bsOff
    check actionCount == 3

  test "radio buttons select one sibling without toggling off":
    var actionCount = 0
    var observedSelection = ""
    let
      root = newView(frame = rect(0, 0, 220, 100))
      first = newRadioButton("First", frame = rect(10, 10, 160, 24))
      second = newRadioButton("Second", frame = rect(10, 42, 160, 24))
      other = newRadioButton("Other", frame = rect(10, 74, 160, 24))
      action = actionSelector("radioAction")
      otherAction = actionSelector("otherRadioAction")

    proc onSelect(sender: DynamicAgent) =
      check sender == DynamicAgent(first) or sender == DynamicAgent(second) or
        sender == DynamicAgent(other)
      if first.state == bsOn:
        observedSelection = "first"
      elif second.state == bsOn:
        observedSelection = "second"
      elif other.state == bsOn:
        observedSelection = "other"
      else:
        observedSelection = "none"
      inc actionCount

    let target = newActionTarget(action, onSelect)
    first.target = target
    first.action = action
    second.target = target
    second.action = action
    other.target = target
    other.action = otherAction
    other.state = bsOn
    root.addSubview(first)
    root.addSubview(second)
    root.addSubview(other)

    discard first.send(performClick(), ActionArgs(sender: first))
    check first.state == bsOn
    check second.state == bsOff
    check other.state == bsOn
    check observedSelection == "first"

    discard second.send(performClick(), ActionArgs(sender: second))
    check first.state == bsOff
    check second.state == bsOn
    check other.state == bsOn
    check observedSelection == "second"

    discard second.send(performClick(), ActionArgs(sender: second))
    check second.state == bsOn
    check observedSelection == "second"
    check actionCount == 3
