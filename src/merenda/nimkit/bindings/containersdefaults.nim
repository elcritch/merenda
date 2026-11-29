## Nim defaults for native widget constructors.
import merenda_nimkit_abi as abi
from ../core/types import Rect, AutoRect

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
