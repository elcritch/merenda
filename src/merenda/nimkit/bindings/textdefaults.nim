## Nim defaults for native widget constructors.
import merenda_nimkit_abi as abi
from ../core/types import Rect, AutoRect

proc newHeadingLabel*(value = "", frame: Rect = AutoRect): Label =
  abi.newHeadingLabel(value, frame)

proc newFormLabel*(value = "", frame: Rect = AutoRect): Label =
  abi.newFormLabel(value, frame)
