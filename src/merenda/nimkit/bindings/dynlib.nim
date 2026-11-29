## NimKit defaults for procedures exposed by the shared library.

from std/times import initDuration
from ../app/animations import linearTiming
from ../core/types import rect, Rect, AutoRect, LayoutPriorityRequired, color, Color
import merenda_nimkit_abi as abi

export rect
export abi except
  newWindow, newView, newStackView, initStackViewFields, newButton, newCheckBox,
  newRadioButton, newTextField, newLabel, newTitleLabel, newStatusLabel, runWindow,
  contentLayoutGuide, pinEdges, initViewFields, newBox, newGroupBox,
  newHorizontalSeparator, newVerticalSeparator, newFormView, newComboBox, newSlider,
  newProgressIndicator, newColorWell, newPopupColorWell, newStepper, newSwitchButton,
  newHeadingLabel, newFormLabel, newCanvasView, initCanvasViewFields, newTableView,
  newTableColumn, reloadData, showWindow, newAnimation, newFrameAnimation,
  newAlphaValueAnimation, initViewController, newViewController, initWindowController,
  newWindowController, initDocumentController, newDocumentController

const AllLayoutEdges* = {leTop, leLeft, leBottom, leRight}

type
  LayoutEdges* = set[LayoutEdge]
  ActionProc* = proc(sender: DynamicAgent) {.closure.}

proc newWindow*(
    title = "KNutella Window", frame: Rect = defaultWindowFrame(), transparent = false
): Window =
  abi.newWindow(title, frame, transparent)

proc initViewFields*(view: View, frame: Rect = AutoRect) =
  abi.initViewFields(view, frame)

proc newView*(frame: Rect = AutoRect): View =
  abi.newView(frame)

proc newView*(name: string, frame: Rect = AutoRect): View =
  abi.newView(name, frame)

proc initStackViewFields*(
    stack: StackView, orientation = laVertical, frame: Rect = AutoRect
) =
  abi.initStackViewFields(stack, orientation, frame)

proc newStackView*(orientation = laVertical, frame: Rect = AutoRect): StackView =
  abi.newStackView(orientation, frame)

proc newButton*(title = "Button", frame: Rect = AutoRect): Button =
  abi.newButton(title, frame)

proc newCheckBox*(title = "Check Box", frame: Rect = AutoRect): Button =
  abi.newCheckBox(title, frame)

proc newRadioButton*(title = "Radio", frame: Rect = AutoRect): Button =
  abi.newRadioButton(title, frame)

proc newTextField*(value = "", frame: Rect = AutoRect): TextField =
  abi.newTextField(value, frame)

proc newLabel*(value = "", style = lsBody, frame: Rect = AutoRect): Label =
  abi.newLabel(value, style, frame)

proc newTitleLabel*(value = "", frame: Rect = AutoRect): Label =
  abi.newTitleLabel(value, frame)

proc newStatusLabel*(value = "", frame: Rect = AutoRect): Label =
  abi.newStatusLabel(value, frame)

proc runWindow*(
    app: Application, window: Window, contentView: View, firstResponder: Responder = nil
) =
  abi.runWindow(app, window, contentView, firstResponder)

proc contentLayoutGuide*(view: View, insets = insets(0)): LayoutGuide =
  abi.contentLayoutGuide(view, insets)

proc pinEdges*(
    view: View,
    toGuide: LayoutGuide,
    insets = insets(0),
    edges = AllLayoutEdges,
    priority = LayoutPriorityRequired,
): seq[LayoutConstraint] {.discardable.} =
  abi.pinEdges(view, toGuide, insets, edges, priority)

proc pinEdges*(
    view, toView: View,
    insets = insets(0),
    edges = AllLayoutEdges,
    priority = LayoutPriorityRequired,
): seq[LayoutConstraint] {.discardable.} =
  abi.pinEdges(view, toView, insets, edges, priority)

proc initViewController*(controller: ViewController, view: View = nil) =
  abi.initViewController(controller, view)

proc newViewController*(view: View = nil): ViewController =
  abi.newViewController(view)

proc initWindowController*(controller: WindowController, window: Window = nil) =
  abi.initWindowController(controller, window)

proc newWindowController*(window: Window = nil): WindowController =
  abi.newWindowController(window)

proc initDocumentController*(controller: DocumentController, app: Application = nil) =
  abi.initDocumentController(controller, app)

proc newDocumentController*(app: Application = nil): DocumentController =
  abi.newDocumentController(app)

proc newAnimation*(
    duration = initDuration(milliseconds = 250), loopCount = 1, direction = adForward
): Animation =
  abi.newAnimation(duration, loopCount, direction)

proc newFrameAnimation*(
    view: View,
    toFrame: Rect,
    duration = initDuration(milliseconds = 250),
    timing = linearTiming(),
): PropertyAnimation[Rect] =
  abi.newFrameAnimation(view, toFrame, duration, timing)

proc newFrameAnimation*(
    view: View,
    fromFrame, toFrame: Rect,
    duration = initDuration(milliseconds = 250),
    timing = linearTiming(),
): PropertyAnimation[Rect] =
  abi.newFrameAnimation(view, fromFrame, toFrame, duration, timing)

proc newAlphaValueAnimation*(
    view: View,
    toAlphaValue: float32,
    duration = initDuration(milliseconds = 250),
    timing = linearTiming(),
): PropertyAnimation[float32] =
  abi.newAlphaValueAnimation(view, toAlphaValue, duration, timing)

proc newAlphaValueAnimation*(
    view: View,
    fromAlphaValue, toAlphaValue: float32,
    duration = initDuration(milliseconds = 250),
    timing = linearTiming(),
): PropertyAnimation[float32] =
  abi.newAlphaValueAnimation(view, fromAlphaValue, toAlphaValue, duration, timing)

proc showWindow*(
    app: Application, window: Window, contentView: View, firstResponder: Responder = nil
): Window {.discardable.} =
  abi.showWindow(app, window, contentView, firstResponder)

proc initCanvasViewFields*(canvas: CanvasView, frame: Rect = AutoRect) =
  abi.initCanvasViewFields(canvas, frame)

proc newCanvasView*(frame: Rect = AutoRect): CanvasView =
  abi.newCanvasView(frame)

proc newBox*(title = "", frame: Rect = AutoRect): Box =
  abi.newBox(title, frame)

proc newGroupBox*(title = "", frame: Rect = AutoRect): Box =
  abi.newGroupBox(title, frame)

proc newHorizontalSeparator*(frame: Rect = AutoRect): Box =
  abi.newHorizontalSeparator(frame)

proc newVerticalSeparator*(frame: Rect = AutoRect): Box =
  abi.newVerticalSeparator(frame)

proc newFormView*(frame: Rect = AutoRect): FormView =
  abi.newFormView(frame)

proc newComboBox*(items: openArray[string] = [], frame: Rect = AutoRect): ComboBox =
  abi.newComboBox(items, frame)

proc newSlider*(
    minValue = 0.0'f32, maxValue = 1.0'f32, value = 0.0'f32, frame: Rect = AutoRect
): Slider =
  abi.newSlider(minValue, maxValue, value, frame)

proc newProgressIndicator*(
    minValue = 0.0'f32, maxValue = 1.0'f32, value = 0.0'f32, frame: Rect = AutoRect
): ProgressIndicator =
  abi.newProgressIndicator(minValue, maxValue, value, frame)

proc newColorWell*(
    choices: openArray[ColorWellChoice],
    selectedColor = color(0.20, 0.48, 0.92, 1.0),
    frame: Rect = AutoRect,
): ColorWell =
  abi.newColorWell(choices, selectedColor, frame)

proc newColorWell*(
    selectedColor = color(0.20, 0.48, 0.92, 1.0), frame: Rect = AutoRect
): ColorWell =
  abi.newColorWell(selectedColor, frame)

proc newSwitchButton*(on = false, frame: Rect = AutoRect): SwitchButton =
  abi.newSwitchButton(on, frame)

proc newStepper*(
    minValue = 0.0'f32,
    maxValue = 100.0'f32,
    value = 0.0'f32,
    increment = 1.0'f32,
    frame: Rect = AutoRect,
): Stepper =
  abi.newStepper(minValue, maxValue, value, increment, frame)

proc newPopupColorWell*(
    choices: openArray[PopupColorChoice],
    selectedColor = color(0.08, 0.09, 0.11, 1.0),
    frame: Rect = AutoRect,
): PopupColorWell =
  abi.newPopupColorWell(choices, selectedColor, frame)

proc newPopupColorWell*(
    selectedColor = color(0.08, 0.09, 0.11, 1.0), frame: Rect = AutoRect
): PopupColorWell =
  abi.newPopupColorWell(selectedColor, frame)

proc newTableView*(frame: Rect = AutoRect): TableView =
  abi.newTableView(frame)

proc newTableColumn*(
    identifier: string,
    title = "",
    width = NaN,
    minWidth = NaN,
    maxWidth = NaN,
    alignment = abi.TextAlignment.taLeft,
    resizePolicy = tcrResizable,
    sizingPolicy = tcspFixed,
): TableColumn =
  abi.newTableColumn(
    identifier, title, width, minWidth, maxWidth, alignment, resizePolicy, sizingPolicy
  )

proc reloadData*(tableView: TableView, updateRows: proc() {.closure.} = nil) =
  abi.reloadData(tableView, updateRows)

proc newHeadingLabel*(value = "", frame: Rect = AutoRect): Label =
  abi.newHeadingLabel(value, frame)

proc newFormLabel*(value = "", frame: Rect = AutoRect): Label =
  abi.newFormLabel(value, frame)
