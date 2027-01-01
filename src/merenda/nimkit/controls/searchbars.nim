## Reusable find controls with optional expressions and replacement actions.

import std/[options, strutils, unicode]

import sigils/core

import ../accessibility/accessibility
import ../app/windows except performKeyEquivalent
import ../containers/[boxes, stackviews]
import ../core/[events, objectvalues, selectors, types]
from ../core/selectors import performKeyEquivalent
import ../responder/keybindings
import ../text/textfields
import ../themes
import ../view/views
import ./[buttons, searchbaroptions, searchbuttons]

export searchbaroptions

const SearchControlSpacing = 6.0'f32

type SearchBar* = ref object of Box
  backwardsSearch*: bool ## Find-next follows older output; arrows remain spatial.
  inputColumn, queryRow, replacementRow: StackView
  xQueryField: TextField
  xReplacementField: TextField
  xReplacementVisible: bool
  disclosureButton: Button
  expressionButton, caseButton: Button
  xRegularExpression, xCaseSensitive, xHasMatches: bool
  errorLabel: Label
  xErrorMessage: string
  replaceButton, replaceAllButton: Button
  onReplace, onReplaceAll: SearchAction
  previousButton, nextButton, closeButton: Button
  onQueryChanged: SearchQueryAction
  onPrevious, onNext, onClose: SearchAction

protocol SearchBarEvents:
  proc searchQueryChanged*(bar: SearchBar, query: string) {.signal.}
  proc searchNavigate*(bar: SearchBar, backwards: bool) {.signal.}
  proc searchDismissRequested*(bar: SearchBar) {.signal.}
  proc searchReplaceRequested*(bar: SearchBar, all: bool) {.signal.}

proc searchBarAction(self: DynamicAgent, invocation: var Invocation)

proc bindSearchTarget(bar: SearchBar, control: Control, action: ActionSelector) =
  control.target = bar
  discard bar.replaceMethod(action, DynamicMethod(searchBarAction))

proc focusSearch(bar: SearchBar, replacing: bool): bool

proc setNavigationEnabled(bar: SearchBar, enabled: bool) =
  bar.previousButton.enabled = enabled
  bar.nextButton.enabled = enabled

proc activatePrevious(bar: SearchBar) =
  if bar.isNil:
    return
  if not bar.onPrevious.isNil:
    bar.onPrevious()
  emit bar.searchNavigate(true)

proc activateNext(bar: SearchBar) =
  if bar.isNil:
    return
  if not bar.onNext.isNil:
    bar.onNext()
  emit bar.searchNavigate(false)

proc activateClose(bar: SearchBar) =
  if bar.isNil:
    return
  if not bar.onClose.isNil:
    bar.onClose()
  emit bar.searchDismissRequested()

proc activateReplacement(bar: SearchBar, all: bool) =
  let action = (if all: bar.onReplaceAll else: bar.onReplace)
  if not action.isNil:
    action()
  emit bar.searchReplaceRequested(all)

protocol SearchBarKeyEquivalents of ResponderCommandDispatchProtocol:
  method performKeyEquivalent(bar: SearchBar, event: KeyEvent): bool =
    if event.key == keyF:
      if event.modifiers == shortcutModifiers():
        return bar.focusSearch(replacing = false)
      if event.modifiers == shortcutModifiers() + {kmOption}:
        return bar.focusSearch(replacing = true)
    if event.key == keyG:
      if event.modifiers == shortcutModifiers():
        if bar.backwardsSearch:
          bar.activatePrevious()
        else:
          bar.activateNext()
        return true
      if event.modifiers == shortcutModifiers() + {kmShift}:
        if bar.backwardsSearch:
          bar.activateNext()
        else:
          bar.activatePrevious()
        return true
    let owner = bar.window()
    if not (owner of Window):
      return
    let window = Window(owner)
    let command = window.keyBindings().commandFor(event)
    if command.isNone:
      return
    if command.get().name == cancelOperation().name:
      bar.activateClose()
      return true
    let field = window.fieldEditorClient()
    if field.isNil or (field != bar.xQueryField and field != bar.xReplacementField):
      return
    if command.get().name == moveUp().name:
      bar.activatePrevious()
    elif command.get().name == moveDown().name:
      bar.activateNext()
    elif command.get().name == insertNewline().name:
      if field == bar.xReplacementField:
        bar.activateReplacement(all = false)
      elif bar.backwardsSearch:
        bar.activatePrevious()
      else:
        bar.activateNext()
    else:
      return
    true

protocol SearchBarMouseEvents of ResponderEventProtocol:
  # Children handle their own events. Consume unhandled panel clicks here so
  # padding and disabled controls cannot move the underlying editor's cursor.
  method mouseDown(bar: SearchBar, event: MouseEvent): bool =
    true

  method mouseUp(bar: SearchBar, event: MouseEvent): bool =
    true

  method mouseDragged(bar: SearchBar, event: MouseEvent): bool =
    true

  method rightMouseDown(bar: SearchBar, event: MouseEvent): bool =
    true

  method rightMouseUp(bar: SearchBar, event: MouseEvent): bool =
    true

proc searchQueryDidChange(bar: SearchBar, sender: DynamicAgent) {.slot.} =
  discard sender
  if not bar.onQueryChanged.isNil:
    bar.onQueryChanged(bar.xQueryField.text())
  emit bar.searchQueryChanged(bar.xQueryField.text())

protocol SearchBarSizing of ViewLayoutProtocol:
  method layoutIntrinsicContentSize(bar: SearchBar): IntrinsicSize =
    let size = Box(bar).intrinsicContentSize().resolveIntrinsicSize(initSize(0, 0))
    initIntrinsicSize(SearchBarWidth, size.height)

proc newSearchBar*(
    accessibilitySubject = "text",
    onQueryChanged: SearchQueryAction = nil,
    onPrevious: SearchAction = nil,
    onNext: SearchAction = nil,
    onClose: SearchAction = nil,
    frame: Rect = AutoRect,
): SearchBar =
  ## Construct ordinary find controls. The containing view owns their placement.
  ## Call enableExpressions and optionally
  ## enableReplacement, or use TextSearchController to wire a data adapter.
  result = SearchBar(
    onQueryChanged: onQueryChanged,
    onPrevious: onPrevious,
    onNext: onNext,
    onClose: onClose,
  )
  result.initBoxFields(frame = frame)
  result.addStyleClass(PopoverBoxStyleClass)
  result.backdropBlurRadius = 20
  result.backdropTintOpacity = 0.78
  discard result.withProtocol(SearchBarKeyEquivalents)
  discard result.withProtocol(SearchBarMouseEvents)

  result.xQueryField = newTextField()
  result.xQueryField.objectParseContext =
    initObjectParseContext(trimsWhitespace = false)
  result.xQueryField.accessibilityLabel = "Search " & accessibilitySubject
  result.xQueryField.placeholder = "Search"
  result.previousButton = newSearchButton("↑", symbol = true)
  result.nextButton = newSearchButton("↓", symbol = true)
  result.setNavigationEnabled(false)
  result.closeButton = newSearchButton("×", symbol = true)
  result.errorLabel = newLabel("")
  result.errorLabel.hidden = true
  result.previousButton.accessibilityLabel =
    "Previous " & accessibilitySubject & " match"
  result.previousButton.toolTip = "Previous match"
  result.nextButton.accessibilityLabel = "Next " & accessibilitySubject & " match"
  result.nextButton.toolTip = "Next match"
  result.closeButton.accessibilityLabel = "Close " & accessibilitySubject & " search"
  result.closeButton.toolTip = "Close search"
  result.queryRow = newStackView(laHorizontal)
  result.queryRow.spacing = SearchControlSpacing
  result.queryRow.alignment = svaCenter
  result.queryRow.addArrangedSubview(result.xQueryField, svspFillAvailableWidth)
  result.inputColumn = newStackView(laVertical)
  result.inputColumn.spacing = SearchControlSpacing
  result.inputColumn.distribution = svdNatural
  result.inputColumn.addArrangedSubview(result.queryRow, result.errorLabel)
  let navigation = newStackView(laHorizontal)
  navigation.spacing = SearchControlSpacing
  navigation.alignment = svaCenter
  navigation.edgeInsets = insets(3, 0, 0, 0)
  navigation.addArrangedSubview(
    result.previousButton, result.nextButton, result.closeButton
  )
  let content = newStackView(laHorizontal)
  content.spacing = SearchControlSpacing
  content.alignment = svaLeading
  content.addArrangedSubview(result.inputColumn, svspFillAvailableWidth)
  content.addArrangedSubview(navigation)
  result.contentView = content
  discard result.withProtocol(SearchBarSizing)
  result.hidden = true

  result.xQueryField.connect(textDidChange, result, searchQueryDidChange)
  result.bindSearchTarget(
    result.previousButton, actionSelector(sig"nimkit.searchPrevious")
  )
  result.previousButton.action = actionSelector(sig"nimkit.searchPrevious")
  result.bindSearchTarget(result.nextButton, actionSelector(sig"nimkit.searchNext"))
  result.nextButton.action = actionSelector(sig"nimkit.searchNext")
  result.bindSearchTarget(result.closeButton, actionSelector(sig"nimkit.searchClose"))
  result.closeButton.action = actionSelector(sig"nimkit.searchClose")

func queryField*(bar: SearchBar): TextField =
  if not bar.isNil:
    result = bar.xQueryField

proc query*(bar: SearchBar): string =
  if not bar.isNil:
    result = bar.xQueryField.text()

proc `query=`*(bar: SearchBar, query: string) =
  if not bar.isNil:
    bar.xQueryField.text = query

proc `hasMatches=`*(bar: SearchBar, hasMatches: bool) =
  if not bar.isNil:
    bar.xHasMatches = hasMatches
    bar.setNavigationEnabled(hasMatches)
    if not bar.replaceButton.isNil:
      bar.replaceButton.enabled = hasMatches and bar.xErrorMessage.len == 0
      bar.replaceAllButton.enabled = bar.replaceButton.enabled

proc `errorMessage=`*(bar: SearchBar, message: string) =
  if bar.xErrorMessage == message:
    return
  bar.xErrorMessage = message
  bar.errorLabel.text = message
  bar.errorLabel.toolTip = message
  bar.errorLabel.hidden = message.len == 0
  bar.hasMatches = bar.xHasMatches
  bar.invalidateIntrinsicContentSize()
  bar.setNeedsLayout()

func errorMessage*(bar: SearchBar): string =
  bar.xErrorMessage

func regularExpression*(bar: SearchBar): bool =
  bar.xRegularExpression

proc `regularExpression=`*(bar: SearchBar, enabled: bool) =
  bar.xRegularExpression = enabled
  if not bar.expressionButton.isNil:
    bar.expressionButton.state = if enabled: bsOn else: bsOff
  if not bar.xReplacementField.isNil:
    bar.xReplacementField.accessibilityLabel =
      if enabled: "Replace with (capture template)" else: "Replace with (literal text)"
    bar.xReplacementField.toolTip =
      if enabled:
        "Reni replacement: $0, $1, ${name}, $$"
      else:
        "Literal replacement text"
  if not bar.onQueryChanged.isNil:
    bar.onQueryChanged(bar.query())
  emit bar.searchQueryChanged(bar.query())

proc enableExpressions*(bar: SearchBar) =
  ## Offer opt-in Reni matching for a content search target.
  if not bar.expressionButton.isNil:
    return
  bar.expressionButton = newExpressionButton()
  bar.queryRow.insertArrangedSubview(
    bar.expressionButton, if bar.disclosureButton.isNil: 1 else: 2
  )
  bar.expressionButton.action = actionSelector(sig"nimkit.searchExpressions")
  bar.bindSearchTarget(bar.expressionButton, bar.expressionButton.action)

func caseSensitive*(bar: SearchBar): bool =
  bar.xCaseSensitive

proc `caseSensitive=`*(bar: SearchBar, enabled: bool) =
  bar.xCaseSensitive = enabled
  if not bar.caseButton.isNil:
    bar.caseButton.state = if enabled: bsOn else: bsOff
  if not bar.onQueryChanged.isNil:
    bar.onQueryChanged(bar.query())
  emit bar.searchQueryChanged(bar.query())

proc enableCaseSensitivity*(bar: SearchBar) =
  if not bar.caseButton.isNil:
    return
  bar.caseButton = newSearchButton("Aa")
  bar.caseButton.buttonType = btToggle
  bar.caseButton.state = if bar.xCaseSensitive: bsOn else: bsOff
  bar.caseButton.accessibilityLabel = "Match case"
  bar.caseButton.toolTip = "Match case"
  bar.queryRow.addArrangedSubview(bar.caseButton)
  bar.caseButton.action = actionSelector(sig"nimkit.searchCaseSensitive")
  bar.bindSearchTarget(bar.caseButton, bar.caseButton.action)

func replacementVisible*(bar: SearchBar): bool =
  bar.xReplacementVisible

proc `replacementVisible=`*(bar: SearchBar, visible: bool) =
  ## Reveal replacement controls without changing the query or replacement text.
  if bar.xReplacementField.isNil:
    return
  let owner = bar.window()
  if not visible and owner of Window:
    let window = Window(owner)
    if window.fieldEditorClient() == bar.xReplacementField or
        window.firstResponder() == bar.replaceButton or
        window.firstResponder() == bar.replaceAllButton:
      discard window.makeFirstResponder(bar.xQueryField)
  bar.xReplacementVisible = visible
  bar.replacementRow.hidden = not visible
  bar.xReplacementField.hidden = not visible
  bar.replaceButton.hidden = not visible
  bar.replaceAllButton.hidden = not visible
  bar.disclosureButton.showSearchDisclosure(visible)
  bar.disclosureButton.accessibilityLabel =
    if visible: "Hide replacement controls" else: "Show replacement controls"
  bar.disclosureButton.toolTip = bar.disclosureButton.accessibilityLabel()
  bar.invalidateIntrinsicContentSize()
  bar.setNeedsLayout()

proc focusSearch(bar: SearchBar, replacing: bool): bool =
  if replacing and bar.xReplacementField.isNil:
    return
  let owner = bar.window()
  if owner of Window:
    bar.replacementVisible = replacing
    result = Window(owner).makeFirstResponder(bar.xQueryField)
    bar.xQueryField.selectedRange = initTextRange(0, bar.query().runeLen)

proc replacementDidChange(bar: SearchBar, sender: DynamicAgent) {.slot.} =
  discard sender
  if bar.xErrorMessage.startsWith("Replacement error:"):
    bar.errorMessage = ""

proc enableReplacement*(
    bar: SearchBar, onReplace: SearchAction = nil, onReplaceAll: SearchAction = nil
) =
  ## Add initially collapsed replacement controls to an editable search target.
  bar.onReplace = onReplace
  bar.onReplaceAll = onReplaceAll
  if not bar.xReplacementField.isNil:
    return
  bar.xReplacementField = newTextField()
  bar.xReplacementField.objectParseContext =
    initObjectParseContext(trimsWhitespace = false)
  bar.xReplacementField.accessibilityLabel = "Replace with (literal text)"
  bar.xReplacementField.placeholder = "Replace with"
  bar.replaceButton = newSearchButton("Replace")
  bar.replaceAllButton = newSearchButton("Replace All")
  bar.disclosureButton = newSearchButton("›", symbol = true)
  bar.replaceButton.accessibilityLabel = "Replace match"
  bar.replaceAllButton.accessibilityLabel = "Replace all matches"
  bar.replacementRow = newStackView(laHorizontal)
  bar.replacementRow.spacing = SearchControlSpacing
  bar.replacementRow.alignment = svaCenter
  bar.replacementRow.addArrangedSubview(bar.xReplacementField, svspFillAvailableWidth)
  bar.replacementRow.addArrangedSubview(bar.replaceButton, bar.replaceAllButton)
  bar.inputColumn.insertArrangedSubview(bar.replacementRow, 1)
  bar.queryRow.insertArrangedSubview(bar.disclosureButton, 0)
  bar.disclosureButton.action = actionSelector(sig"nimkit.toggleReplacement")
  bar.bindSearchTarget(bar.disclosureButton, bar.disclosureButton.action)
  bar.xReplacementField.connect(textDidChange, bar, replacementDidChange)
  bar.replaceButton.action = actionSelector(sig"nimkit.replaceMatch")
  bar.bindSearchTarget(bar.replaceButton, bar.replaceButton.action)
  bar.replaceAllButton.action = actionSelector(sig"nimkit.replaceAllMatches")
  bar.bindSearchTarget(bar.replaceAllButton, bar.replaceAllButton.action)
  bar.replacementVisible = false
  bar.hasMatches = bar.xHasMatches

func replacementField*(bar: SearchBar): TextField =
  bar.xReplacementField

proc close*(bar: SearchBar) =
  ## Detach the controls and release action callbacks owned by the search host.
  bar.onQueryChanged = nil
  bar.onPrevious = nil
  bar.onNext = nil
  bar.onClose = nil
  bar.onReplace = nil
  bar.onReplaceAll = nil
  bar.hidden = true
  bar.removeFromSuperview()

proc searchBarAction(self: DynamicAgent, invocation: var Invocation) =
  let bar = SearchBar(self)
  invocation.setResult(())
  case $invocation.selector
  of "nimkit.searchPrevious":
    bar.activatePrevious()
  of "nimkit.searchNext":
    bar.activateNext()
  of "nimkit.searchClose":
    bar.activateClose()
  of "nimkit.searchExpressions", "nimkit.toggleReplacement":
    if $invocation.selector == "nimkit.searchExpressions":
      bar.regularExpression = bar.expressionButton.state == bsOn
    else:
      bar.replacementVisible = not bar.replacementVisible
    let owner = bar.window()
    if owner of Window:
      discard Window(owner).makeFirstResponder(bar.xQueryField)
  of "nimkit.searchCaseSensitive":
    bar.caseSensitive = bar.caseButton.state == bsOn
    let owner = bar.window()
    if owner of Window:
      discard Window(owner).makeFirstResponder(bar.xQueryField)
  of "nimkit.replaceMatch":
    bar.activateReplacement(all = false)
  of "nimkit.replaceAllMatches":
    bar.activateReplacement(all = true)
  else:
    discard
