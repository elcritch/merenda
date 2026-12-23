import std/[tables, unittest]

import figdraw
import sigils/core

import merenda/nimkit

type
  ComboDataSource = ref object of Responder
    items: seq[string]
    countCalls: int
    itemCalls: int

  ComboLayoutSpy = ref object of Agent
    reasons: seq[LayoutInvalidationReason]

  SizedComboDataSource = ref object of Responder
    items: seq[string]
    countCalls: int
    itemCalls: int
    widthCalls: int
    intrinsicWidth: float32

  ComboDelegate = ref object of Responder
    changingCount: int
    changedCount: int
    lastSender: DynamicAgent

protocol ComboDataSourceMethods of ComboBoxDataSource:
  method itemCount(source: ComboDataSource, comboBox: ComboBox): int =
    inc source.countCalls
    source.items.len

  method objectValueAtIndex(
      source: ComboDataSource, comboBox: ComboBox, index: int
  ): string =
    inc source.itemCalls
    if index < 0 or index >= source.items.len:
      return ""
    source.items[index]

protocol SizedComboDataSourceMethods of ComboBoxDataSource:
  method itemCount(source: SizedComboDataSource, comboBox: ComboBox): int =
    inc source.countCalls
    source.items.len

  method objectValueAtIndex(
      source: SizedComboDataSource, comboBox: ComboBox, index: int
  ): string =
    inc source.itemCalls
    if index < 0 or index >= source.items.len:
      return ""
    source.items[index]

  method comboBoxIntrinsicContentWidth(
      source: SizedComboDataSource, comboBox: ComboBox
  ): float32 =
    inc source.widthCalls
    source.intrinsicWidth

proc recordLayout(spy: ComboLayoutSpy, reason: LayoutInvalidationReason) {.slot.} =
  spy.reasons.add reason

protocol ComboDelegateEvents from ComboDelegate:
  includes ComboBoxEvents

  proc selectionIsChanging(delegate: ComboDelegate, sender: DynamicAgent) {.slot.} =
    inc delegate.changingCount
    delegate.lastSender = sender

  proc selectionDidChange(delegate: ComboDelegate, sender: DynamicAgent) {.slot.} =
    inc delegate.changedCount
    delegate.lastSender = sender

proc newComboDataSource(items: openArray[string]): ComboDataSource =
  result = ComboDataSource(items: @items)
  initResponder(result)
  discard result.withProtocol(ComboDataSourceMethods)

proc newSizedComboDataSource(
    items: openArray[string], intrinsicWidth: float32
): SizedComboDataSource =
  result = SizedComboDataSource(items: @items, intrinsicWidth: intrinsicWidth)
  initResponder(result)
  discard result.withProtocol(SizedComboDataSourceMethods)

proc newComboDelegate(): ComboDelegate =
  result = ComboDelegate()
  initResponder(result)
  result = result.withProto()

suite "nimkit comboboxes":
  test "bulk options replace storage with one metrics invalidation":
    let
      combo = newComboBox(frame = rect(0, 0, 140, 26))
      spy = ComboLayoutSpy()
      initialOptions = [
        initComboBoxOption("one", "One"),
        initComboBoxOption("two", "Two"),
        initComboBoxOption("hidden", "Hidden", hidden = true),
      ]
      replacementOptions = [
        initComboBoxOption("zero", "Zero"),
        initComboBoxOption("two", "Second"),
        initComboBoxOption("three", "Three"),
      ]

    combo.setOptions(initialOptions)
    combo.selectOptionWithIdentifier("two")
    combo.connect(layoutInputChanged, spy, recordLayout)

    combo.setOptions(replacementOptions)

    check spy.reasons == @[lirIntrinsic]
    check combo.numberOfItems() == 3
    check combo.selectedOptionIdentifier() == "two"
    check combo.selectedIndex() == 1
    check combo.stringValue() == "Second"

    combo.optionFilterText = "thr"
    check combo.numberOfItems() == 1
    check combo.optionIdentifierAtIndex(0) == "three"
    check combo.indexOfOptionIdentifier("three") == 0

  test "data source count is cached until reload":
    let
      combo = newComboBox(frame = rect(0, 0, 140, 26))
      source = newComboDataSource(["Red", "Green", "Blue"])

    combo.dataSource = source
    check source.countCalls == 1
    check source.itemCalls == 0

    for iteration in 0 ..< 100:
      check combo.numberOfItems() == 3
    check source.countCalls == 1

    source.items.add "Orange"
    combo.reloadData()
    check combo.numberOfItems() == 4
    check source.countCalls == 2

  test "intrinsic sizing caches measurements and accepts width hints":
    let
      combo = newComboBox(frame = rect(0, 0, 140, 26))
      source = newSizedComboDataSource(["Short", "A much longer item"], 240.0)

    combo.dataSource = source
    let hintedSize = combo.intrinsicContentSize()
    check source.widthCalls == 1
    check source.itemCalls == 0
    check hintedSize.width > source.intrinsicWidth

    discard combo.intrinsicContentSize()
    check source.widthCalls == 1
    check source.itemCalls == 0

    combo.sizingMode = cbsmSelectedItem
    let selectedSize = combo.intrinsicContentSize()
    check selectedSize.width < hintedSize.width
    check source.widthCalls == 1
    check source.itemCalls == 0

    combo.preferredContentWidth = 180.0
    combo.sizingMode = cbsmPreferredWidth
    let preferredSize = combo.intrinsicContentSize()
    check combo.preferredContentWidth() == 180.0
    check preferredSize.width > 180.0
    check preferredSize.width < hintedSize.width

    combo.sizingMode = cbsmWidestItem
    discard combo.intrinsicContentSize()
    check source.widthCalls == 2
    combo.reloadData()
    discard combo.intrinsicContentSize()
    check source.widthCalls == 3

  test "widest-item sizing enumerates an unhinted source once per reload":
    let
      combo = newComboBox(frame = rect(0, 0, 140, 26))
      source = newComboDataSource(["One", "Two", "Three"])

    combo.dataSource = source
    discard combo.intrinsicContentSize()
    check source.itemCalls == 3

    discard combo.intrinsicContentSize()
    check source.itemCalls == 3

    combo.reloadData()
    discard combo.intrinsicContentSize()
    check source.itemCalls == 6

  test "combo box stores local items and syncs selected string":
    let combo = newComboBox(["Small", "Medium"], frame = rect(0, 0, 140, 26))

    check combo.conformsTo(ComboBoxProtocol)
    check combo.numberOfItems == 2
    check combo.itemAtIndex(1) == "Medium"
    check combo.indexOfItem("Small") == 0
    check combo.indexOfSelectedItem() == -1

    combo.maxVisibleItems = 3
    combo.itemHeight = 18.0
    combo.editable = false
    check combo.maxVisibleItems == 3
    check combo.itemHeight == 18.0
    check not combo.editable

    combo.selectedIndex = 1
    check combo.selectedIndex == 1
    check combo.stringValue == "Medium"

    combo.text = "Custom"
    check combo.stringValue == "Custom"
    check combo.indexOfSelectedItem() == -1

    combo.insertItem("Large", 2)
    check combo.numberOfItems == 3
    check combo.itemAtIndex(2) == "Large"

    combo.removeItemAtIndex(0)
    check combo.numberOfItems == 2
    combo.removeAllItems()
    check combo.numberOfItems == 0
    check combo.stringValue == ""

  test "combo box resolves items from data source and emits activation signal":
    let
      combo = newComboBox(frame = rect(0, 0, 140, 26))
      source = newComboDataSource(["Red", "Green", "Blue"])
      delegate = newComboDelegate()
      action = actionSelector("comboSelectionChanged")

    var
      actionCount = 0
      actionSender: DynamicAgent

    proc onChanged(sender: DynamicAgent) =
      inc actionCount
      actionSender = sender

    combo.dataSource = source
    delegate.observeProtocol(combo, ComboBoxEvents)
    combo.target = newActionTarget(action, onChanged)
    combo.action = action

    check combo.numberOfItems == 3
    check combo.itemAtIndex(2) == "Blue"

    combo.text = "Green"
    check combo.indexOfSelectedItem() == 1

    combo.activateItemAtIndex(2)
    check combo.stringValue == "Blue"
    check combo.indexOfSelectedItem() == 2
    check delegate.changedCount == 1
    check delegate.lastSender == DynamicAgent(combo)
    check actionCount == 1
    check actionSender == DynamicAgent(combo)

  test "combo box stores rich options and preserves selected identity":
    let combo = newComboBox(frame = rect(0, 0, 140, 26))

    combo.addOption(initComboBoxOption("low", "Low", toObj(1)))
    combo.addOption(initComboBoxOption("hidden", "Hidden", toObj(2), hidden = true))
    combo.addOption(initComboBoxOption("separator", separator = true))
    combo.addOption(
      initComboBoxOption(
        "high",
        "High",
        toObj(3),
        enabled = false,
        tooltip = "Unavailable",
        searchText = "maximum",
      )
    )

    check combo.numberOfItems == 3
    check combo.optionIdentifierAtIndex(0) == "low"
    check combo.indexOfOptionIdentifier("hidden") == -1
    check combo.optionIsSeparatorAtIndex(1)
    check not combo.optionIsEnabledAtIndex(2)
    check combo.optionAtIndex(2).tooltip == "Unavailable"
    check combo.itemObjectValueAtIndex(0).requireInt() == 1

    combo.selectOptionWithIdentifier("low")
    check combo.selectedOptionIdentifier() == "low"
    check combo.indexOfSelectedItem() == 0
    check combo.stringValue == "Low"
    check combo.objectValue.requireInt() == 1

    combo.insertOption(initComboBoxOption("tiny", "Tiny", toObj(0)), 0)
    check combo.selectedOptionIdentifier() == "low"
    check combo.indexOfSelectedItem() == 1
    check combo.objectValue.requireInt() == 1

    combo.text = "Low"
    check combo.indexOfSelectedItem() == 1
    check combo.selectedOptionIdentifier() == ""
    check combo.objectValue.requireString() == "Low"

  test "combo option list adapter filters and type-ahead uses search text":
    let
      window = newWindow("Combo options", frame = rect(0, 0, 240, 160))
      root = newView(frame = rect(0, 0, 240, 160))
      combo = newComboBox(frame = rect(10, 10, 140, 24))
      options = newComboBoxOptionList(
        [
          initComboBoxOption("apple", "Apple", searchText = "fruit red"),
          initComboBoxOption("banana", "Banana", searchText = "fruit yellow"),
          initComboBoxOption("apricot", "Apricot", searchText = "fruit orange"),
          initComboBoxOption("hidden", "Hidden", hidden = true),
        ]
      )

    combo.editable = false
    combo.dataSource = options
    root.addSubview(combo)
    window.setContentView(root)

    check combo.numberOfItems == 3
    combo.optionFilterText = "ap"
    check options.filterText == "ap"
    check combo.numberOfItems == 2
    check combo.itemAtIndex(0) == "Apple"
    check combo.itemAtIndex(1) == "Apricot"
    check combo.indexOfOptionIdentifier("banana") == -1
    check options.find("apricot") == 1
    check options.optionAt(1).identifier == "apricot"
    check options.optionAt(-1).identifier == ""

    combo.optionFilterText = ""
    check window.makeFirstResponder(combo)
    check window.dispatchKeyDown(KeyEvent(text: "y", key: keyY, keyCode: keyY.ord))
    check combo.selectedOptionIdentifier() == "banana"
    check combo.stringValue == "Banana"
    combo.optionFilterText = "ap"
    check options.find("banana") == -1
    check options.delete("banana")
    check options.sourceLen == 3
    combo.optionFilterText = ""
    check options.find("banana") == -1

  test "disabled and separator combo options are not activated":
    let
      window = newWindow("Combo disabled options", frame = rect(0, 0, 240, 160))
      root = newView(frame = rect(0, 0, 240, 160))
      combo = newComboBox(frame = rect(10, 10, 140, 24))

    combo.addOption(initComboBoxOption("one", "One"))
    combo.addOption(initComboBoxOption("separator", separator = true))
    combo.addOption(initComboBoxOption("two", "Two", enabled = false))
    combo.addOption(initComboBoxOption("three", "Three"))
    root.addSubview(combo)
    window.setContentView(root)

    combo.activateItemAtIndex(1)
    check combo.selectedOptionIdentifier() == ""
    combo.activateItemAtIndex(2)
    check combo.selectedOptionIdentifier() == ""

    check window.makeFirstResponder(combo)
    check window.dispatchKeyDown(KeyEvent(key: keyArrowDown, keyCode: keyArrowDown.ord))
    check combo.popupOpen
    check combo.highlightedIndex == 0
    check window.dispatchKeyDown(KeyEvent(key: keyArrowDown, keyCode: keyArrowDown.ord))
    check combo.highlightedIndex == 3
    check window.dispatchKeyDown(KeyEvent(key: keyEnter, keyCode: keyEnter.ord))
    check combo.selectedOptionIdentifier() == "three"
    check combo.stringValue == "Three"

  test "tab and backtab dismiss combo popups and advance from the combo":
    for editable in [false, true]:
      for backwards in [false, true]:
        let
          window = newWindow("Combo tab", frame = rect(0, 0, 320, 200))
          root = newView(frame = rect(0, 0, 320, 200))
          previous = newView(frame = rect(8, 8, 100, 24))
          combo = newComboBox(["One", "Two"], frame = rect(8, 40, 100, 24))
          following = newView(frame = rect(8, 72, 100, 24))
        defer:
          window.close()
        previous.focusable = true
        following.focusable = true
        combo.editable = editable
        combo.popupPresentation = ppInline
        combo.selectedIndex = 0
        for view in [previous, View(combo), following]:
          root.addSubview(view)
        window.setContentView(root)
        require window.makeFirstResponder(combo)
        combo.openPopup()
        require combo.popupOpen()
        require window.firstResponder() of PopupListView
        combo.highlightedIndex = 1

        let
          modifiers: set[KeyModifier] =
            if backwards:
              {kmShift}
            else:
              {}
          expected = if backwards: previous else: following
        check window.dispatchKeyDown(KeyEvent(key: keyTab, modifiers: modifiers))
        check not combo.popupOpen()
        check not window.hasActiveTransientSession()
        let focusAdvanced = window.firstResponder() == expected
        check focusAdvanced
        check expected.isFocusVisible()
        check combo.selectedIndex() == 0
        check combo.stringValue() == "One"

  test "mouse opens popup and selects clicked item":
    let
      window = newWindow("Combo mouse", frame = rect(0, 0, 240, 160))
      root = newView(frame = rect(0, 0, 240, 160))
      combo = newComboBox(["Low", "Medium", "High"], frame = rect(10, 10, 120, 24))

    combo.itemHeight = 20.0
    root.addSubview(combo)
    window.setContentView(root)

    check window.mouseDownAt(initPoint(20, 20))
    check combo.popupOpen
    check combo.highlightedIndex == 0
    check window.mouseUpAt(initPoint(20, 20))
    check combo.popupOpen

    let mediumPoint = initPoint(20, 10 + 24 + 1 + 20 + 10)
    check window.mouseDownAt(mediumPoint)
    check combo.highlightedIndex == 1
    check window.mouseUpAt(mediumPoint)
    check not combo.popupOpen
    check combo.indexOfSelectedItem() == 1
    check combo.stringValue == "Medium"

  test "themed popup rows give way to an explicit item height":
    let combo = newComboBox(["Low", "Medium"], frame = rect(0, 0, 120, 24))
    combo.appearance = initAppearance(initMacOSTheme())
    let plainHeight = combo.popupItemHeight()
    check plainHeight == combo.itemHeight
    combo.appearance = initAppearance(initWindows11Theme())
    check combo.popupItemHeight() == 28
    # Assigning the current default still counts as a choice.
    combo.itemHeight = combo.itemHeight
    check combo.popupItemHeight() == plainHeight

  test "popup presentation falls back inline without a native popup host":
    let
      window = newWindow("Combo popup presentation", frame = rect(0, 0, 220, 150))
      root = newView(frame = rect(0, 0, 220, 150))
      combo = newComboBox(["Low", "Medium", "High"], frame = rect(10, 20, 120, 26))
      otherWindow = newWindow("Other popup policy")

    root.addSubview(combo)
    window.setContentView(root)

    check combo.popupPresentation == ppAutomatic
    check window.popupPresentation == ppAutomatic
    check not window.supportsNativePopupWindows()
    check window.effectivePopupPresentation == ppInline

    combo.popupPresentation = ppWindow
    combo.popupOpen = true
    check combo.popupOpen
    check PopupDrawLevel in window.buildRenders().layers

    combo.closePopup()
    combo.popupPresentation = ppInline
    combo.popupOpen = true
    check combo.popupOpen
    let inlineRenders = window.buildRenders()
    check PopupDrawLevel in inlineRenders.layers
    var
      hasTopRoundedRow = false
      hasBottomRoundedRow = false
    for node in inlineRenders.layers[PopupDrawLevel].nodes:
      if node.kind != nkRectangle:
        continue
      if node.corners[dcTopLeft] > 0'u16 and node.corners[dcBottomLeft] == 0'u16:
        hasTopRoundedRow = true
      if node.corners[dcTopLeft] == 0'u16 and node.corners[dcBottomLeft] > 0'u16:
        hasBottomRoundedRow = true
    check hasTopRoundedRow
    check hasBottomRoundedRow

    combo.closePopup()
    combo.popupPresentation = ppAutomatic
    window.setPopupPresentation(ppInline)
    combo.popupOpen = true
    check combo.popupPresentation == ppAutomatic
    check otherWindow.popupPresentation == ppAutomatic
    check window.effectivePopupPresentation == ppInline
    check PopupDrawLevel in window.buildRenders().layers

  test "open popup wins hit testing over overlapping sibling controls":
    let
      window = newWindow("Combo popup", frame = rect(0, 0, 240, 180))
      root = newView(frame = rect(0, 0, 240, 180))
      priority = newComboBox(["Low", "Medium", "High"], frame = rect(10, 10, 140, 24))
      color = newComboBox(["Red", "Green", "Blue"], frame = rect(10, 48, 140, 24))

    priority.itemHeight = 20.0
    color.itemHeight = 20.0
    root.addSubview(priority)
    root.addSubview(color)
    window.setContentView(root)

    check window.mouseDownAt(initPoint(20, 20))
    check priority.popupOpen
    check window.mouseUpAt(initPoint(20, 20))
    check priority.popupOpen

    let mediumPoint = initPoint(20, 10 + 24 + 1 + 20 + 10)
    check color.bounds().contains(color.pointFromView(mediumPoint, root))
    check root.hitTest(mediumPoint) == priority
    check window.mouseDownAt(mediumPoint)
    check priority.highlightedIndex == 1
    check window.mouseUpAt(mediumPoint)
    check priority.indexOfSelectedItem() == 1
    check priority.stringValue == "Medium"
    check not priority.popupOpen
    check not color.popupOpen
    check color.indexOfSelectedItem() == -1

  test "keyboard opens navigates confirms and cancels popup":
    let
      window = newWindow("Combo keys", frame = rect(0, 0, 240, 160))
      root = newView(frame = rect(0, 0, 240, 160))
      combo = newComboBox(["Low", "Medium", "High"], frame = rect(10, 10, 120, 24))
      action = actionSelector("comboKeyboardChanged")

    var actionCount = 0

    proc onChanged(sender: DynamicAgent) =
      if sender == DynamicAgent(combo):
        inc actionCount

    combo.target = newActionTarget(action, onChanged)
    combo.action = action
    root.addSubview(combo)
    window.setContentView(root)

    check window.makeFirstResponder(combo)
    check window.dispatchKeyDown(KeyEvent(key: keyArrowDown, keyCode: keyArrowDown.ord))
    check combo.popupOpen
    check combo.highlightedIndex == 0

    check window.dispatchKeyDown(KeyEvent(key: keyArrowDown, keyCode: keyArrowDown.ord))
    check combo.highlightedIndex == 1

    check window.dispatchKeyDown(KeyEvent(key: keyEnter, keyCode: keyEnter.ord))
    check not combo.popupOpen
    check combo.indexOfSelectedItem() == 1
    check combo.stringValue == "Medium"
    check actionCount == 1

    check window.dispatchKeyDown(KeyEvent(key: keyArrowDown, keyCode: keyArrowDown.ord))
    check combo.popupOpen
    check combo.highlightedIndex == 1
    check window.dispatchKeyDown(KeyEvent(key: keyEscape, keyCode: keyEscape.ord))
    check not combo.popupOpen
    check combo.indexOfSelectedItem() == 1

  test "inline popup session handles escape and outside click dismissal":
    let
      window = newWindow("Combo transient", frame = rect(0, 0, 240, 160))
      root = newView(frame = rect(0, 0, 240, 160))
      combo = newComboBox(["Low", "Medium", "High"], frame = rect(10, 10, 120, 24))

    combo.popupPresentation = ppInline
    root.addSubview(combo)
    window.setContentView(root)

    check window.makeFirstResponder(combo)
    check window.dispatchKeyDown(KeyEvent(key: keyArrowDown, keyCode: keyArrowDown.ord))
    check combo.popupOpen
    check window.hasActiveTransientSession()

    check window.dispatchKeyDown(KeyEvent(key: keyEscape, keyCode: keyEscape.ord))
    check not combo.popupOpen
    check not window.hasActiveTransientSession()
    check window.transientDismissReason() == tdrEscape
    check window.firstResponder == combo

    check window.dispatchKeyDown(KeyEvent(key: keyArrowDown, keyCode: keyArrowDown.ord))
    check combo.popupOpen
    check window.hasActiveTransientSession()

    check window.mouseDownAt(initPoint(220, 140))
    check not combo.popupOpen
    check not window.hasActiveTransientSession()
    check window.transientDismissReason() == tdrOutsideClick
    check window.firstResponder == combo

  test "keyboard navigation scrolls popup rows into view":
    let
      window = newWindow("Combo scroll keys", frame = rect(0, 0, 240, 180))
      root = newView(frame = rect(0, 0, 240, 180))
      combo = newComboBox(
        ["One", "Two", "Three", "Four", "Five", "Six", "Seven", "Eight"],
        frame = rect(10, 10, 120, 24),
      )

    combo.popupPresentation = ppInline
    combo.maxVisibleItems = 3
    combo.itemHeight = 20.0
    root.addSubview(combo)
    window.setContentView(root)

    check window.makeFirstResponder(combo)
    check window.dispatchKeyDown(KeyEvent(key: keyArrowDown, keyCode: keyArrowDown.ord))
    check combo.popupOpen
    check combo.highlightedIndex == 0
    check combo.popupFirstItemIndex() == 0

    let popup = combo.popupRect(combo.bounds())
    check popup.size.height == 62.0'f32

    check window.dispatchKeyDown(KeyEvent(key: keyArrowDown, keyCode: keyArrowDown.ord))
    check window.dispatchKeyDown(KeyEvent(key: keyArrowDown, keyCode: keyArrowDown.ord))
    check window.dispatchKeyDown(KeyEvent(key: keyArrowDown, keyCode: keyArrowDown.ord))
    check window.dispatchKeyDown(KeyEvent(key: keyArrowDown, keyCode: keyArrowDown.ord))

    check combo.highlightedIndex == 4
    check combo.popupFirstItemIndex() == 2
    check combo.popupItemRect(combo.bounds(), 1).isEmpty
    check not combo.popupItemRect(combo.bounds(), 2).isEmpty
    check combo.popupItemIndexAtPoint(
      combo.bounds(), initPoint(0.5'f32, combo.bounds().maxY + 10.0'f32)
    ) == -1
    check combo.popupItemIndexAtPoint(
      combo.bounds(), initPoint(8.0'f32, combo.bounds().maxY + 0.5'f32)
    ) == -1
    check combo.popupItemIndexAtPoint(
      combo.bounds(), initPoint(8.0, combo.bounds().maxY + 10.0)
    ) == 2

    check window.dispatchKeyDown(KeyEvent(key: keyEnter, keyCode: keyEnter.ord))
    check not combo.popupOpen
    check combo.indexOfSelectedItem() == 4
    check combo.stringValue == "Five"

  test "popup page home and end keys move highlight through row windows":
    let
      window = newWindow("Combo page keys", frame = rect(0, 0, 240, 180))
      root = newView(frame = rect(0, 0, 240, 180))
      combo = newComboBox(
        ["One", "Two", "Three", "Four", "Five", "Six", "Seven", "Eight"],
        frame = rect(10, 10, 120, 24),
      )

    combo.popupPresentation = ppInline
    combo.maxVisibleItems = 3
    combo.itemHeight = 20.0
    root.addSubview(combo)
    window.setContentView(root)

    check window.makeFirstResponder(combo)
    check window.dispatchKeyDown(KeyEvent(key: keyArrowDown, keyCode: keyArrowDown.ord))
    check combo.popupOpen
    check combo.highlightedIndex == 0
    check combo.popupFirstItemIndex() == 0

    check window.dispatchKeyDown(KeyEvent(key: keyPageDown, keyCode: keyPageDown.ord))
    check combo.highlightedIndex == 3
    check combo.popupFirstItemIndex() == 3

    let
      popup = combo.popupRect(combo.bounds())
      knob = combo.popupScrollerKnobRect(combo.bounds())
    check popup.size.height == 62.0'f32
    check not knob.isEmpty
    check knob.origin.x > popup.origin.x
    check knob.maxX <= popup.maxX
    check knob.origin.y > popup.origin.y
    check rowScrollerKnobRect(popup, 0, 3, 3).isEmpty

    check window.dispatchKeyDown(KeyEvent(key: keyPageDown, keyCode: keyPageDown.ord))
    check combo.highlightedIndex == 6
    check combo.popupFirstItemIndex() == 5

    check window.dispatchKeyDown(KeyEvent(key: keyPageUp, keyCode: keyPageUp.ord))
    check combo.highlightedIndex == 3
    check combo.popupFirstItemIndex() == 3

    check window.dispatchKeyDown(KeyEvent(key: keyEnd, keyCode: keyEnd.ord))
    check combo.highlightedIndex == 7
    check combo.popupFirstItemIndex() == 5

    check window.dispatchKeyDown(KeyEvent(key: keyHome, keyCode: keyHome.ord))
    check combo.highlightedIndex == 0
    check combo.popupFirstItemIndex() == 0

  test "popup border hover keeps keyboard highlight without selection signal noise":
    let
      window = newWindow("Combo hover border", frame = rect(0, 0, 240, 180))
      root = newView(frame = rect(0, 0, 240, 180))
      combo =
        newComboBox(["One", "Two", "Three", "Four"], frame = rect(10, 10, 120, 24))
      delegate = newComboDelegate()

    combo.popupPresentation = ppInline
    combo.maxVisibleItems = 3
    combo.itemHeight = 20.0
    delegate.observeProtocol(combo, ComboBoxEvents)
    root.addSubview(combo)
    window.setContentView(root)

    check window.makeFirstResponder(combo)
    check window.dispatchKeyDown(KeyEvent(key: keyArrowDown, keyCode: keyArrowDown.ord))
    check window.dispatchKeyDown(KeyEvent(key: keyArrowDown, keyCode: keyArrowDown.ord))
    check combo.highlightedIndex == 1
    let changingCount = delegate.changingCount

    check window.mouseMovedAt(initPoint(20.0'f32, 34.5'f32))
    check combo.highlightedIndex == 1
    check delegate.changingCount == changingCount

    check window.mouseMovedAt(
      initPoint(20.0'f32, 10.0'f32 + 24.0'f32 + 1.0'f32 + 45.0'f32)
    )
    check combo.highlightedIndex == 2
    check delegate.changingCount == changingCount + 1

  test "mouse wheel scrolls open inline popup viewport":
    let
      window = newWindow("Combo wheel", frame = rect(0, 0, 240, 180))
      root = newView(frame = rect(0, 0, 240, 180))
      combo = newComboBox(
        ["One", "Two", "Three", "Four", "Five", "Six"], frame = rect(10, 10, 120, 24)
      )

    combo.popupPresentation = ppInline
    combo.maxVisibleItems = 3
    combo.itemHeight = 20.0
    root.addSubview(combo)
    window.setContentView(root)

    check window.mouseDownAt(initPoint(20, 20))
    check combo.popupOpen
    check window.mouseUpAt(initPoint(20, 20))
    check combo.popupOpen
    check combo.popupFirstItemIndex() == 0

    let firstRowPoint = initPoint(20.0, 10.0 + 24.0 + 10.0)
    check window.scrollWheelAt(firstRowPoint, deltaY = -1.0'f32)
    check combo.popupFirstItemIndex() == 1
    check combo.popupItemIndexAtPoint(
      combo.bounds(), initPoint(8.0, combo.bounds().maxY + 10.0)
    ) == 1

    check window.scrollWheelAt(firstRowPoint, deltaY = 1.0'f32)
    check combo.popupFirstItemIndex() == 0

    check combo.controlScrollRows == 1
    combo.controlScrollRows = 2
    check window.scrollWheelAt(
      firstRowPoint, deltaY = -1.0'f32, modifiers = {kmControl}
    )
    check combo.popupFirstItemIndex() == 2
