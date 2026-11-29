## Concrete entry points for controls protocol dispatch.
import ../../nimkit as kit
import ./protocolproperties

proc `title=`*(button: kit.Button, title: string) =
  kit.`title=`(button, title)

proc state*(button: kit.Button): kit.ButtonState =
  kit.state(button)

proc `state=`*(button: kit.Button, state: kit.ButtonState) =
  kit.`state=`(button, state)

proc `buttonType=`*(button: kit.Button, kind: kit.ButtonType) =
  kit.`buttonType=`(button, kind)

proc `allowsMixedState=`*(button: kit.Button, enabled: bool) =
  kit.`allowsMixedState=`(button, enabled)

proc sendAction*(control: kit.Control): bool =
  kit.sendAction(control)

nativeProperty(kit.Control, bool, enabled, `enabled=`)

nativeProperty(kit.ProgressIndicator, float32, value, `value=`)
nativeProperty(kit.ProgressIndicator, float32, minValue, `minValue=`)
nativeProperty(kit.ProgressIndicator, float32, maxValue, `maxValue=`)

nativeProperty(kit.ComboBox, int, selectedIndex, `selectedIndex=`)
nativeProperty(kit.ComboBox, int, maxVisibleItems, `maxVisibleItems=`)
nativeProperty(kit.ComboBox, float32, itemHeight, `itemHeight=`)
nativeProperty(
  kit.ComboBox, kit.PopupPresentation, popupPresentation, `popupPresentation=`
)

nativeProperty(kit.ComboBox, string, stringValue, `stringValue=`)
nativeProperty(kit.ComboBox, bool, popupOpen, `popupOpen=`)

nativeProperty(kit.ProgressIndicator, bool, indeterminate, `indeterminate=`)
nativeProperty(
  kit.ProgressIndicator, bool, displayedWhenStopped, `displayedWhenStopped=`
)
nativeProperty(
  kit.ProgressIndicator, kit.ProgressIndicatorStyle, progressIndicatorStyle,
  `progressIndicatorStyle=`,
)
nativeProperty(kit.ProgressIndicator, float32, animationPhase, `animationPhase=`)

proc selectItemAtIndex*(combo: kit.ComboBox, index: int) =
  kit.selectItemAtIndex(combo, index)

proc incrementBy*(indicator: kit.ProgressIndicator, amount: float32) =
  kit.incrementBy(indicator, amount)

proc animating*(indicator: kit.ProgressIndicator): bool =
  kit.animating(indicator)

proc startAnimation*(indicator: kit.ProgressIndicator) =
  kit.startAnimation(indicator)

proc stopAnimation*(indicator: kit.ProgressIndicator) =
  kit.stopAnimation(indicator)

nativeProperty(kit.SwitchButton, kit.ButtonState, state, `state=`)

nativeProperty(kit.ColorWell, kit.Color, color, `color=`)
