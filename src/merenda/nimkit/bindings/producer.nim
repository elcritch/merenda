## Concrete entry points for NimKit operations supplied by Sigils protocols.
## Binny selects ordinary NimKit procedures directly in native_dynlib.json.

import ../../nimkit as kit

proc addSubview*(view, child: kit.View) =
  kit.addSubview(view, child)

proc `spacing=`*(stack: kit.StackView, spacing: float32) =
  kit.`spacing=`(stack, spacing)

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
