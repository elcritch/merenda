import merenda_nimkit_abi as abi
from ../core/types import Rect, AutoRect

proc initCanvasViewFields*(canvas: CanvasView, frame: Rect = AutoRect) =
  abi.initCanvasViewFields(canvas, frame)

proc newCanvasView*(frame: Rect = AutoRect): CanvasView =
  abi.newCanvasView(frame)
