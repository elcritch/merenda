## Nim defaults for native widget constructors.
import merenda_nimkit_abi as abi
from ../core/types import Rect, AutoRect, Color, color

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
