## Concrete entry points for controls protocol dispatch.
import ../../nimkit as kit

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
