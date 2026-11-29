import merenda_nimkit_abi as abi
from ../core/types import Rect, AutoRect

proc initCanvasViewFields*(canvas: CanvasView, frame: Rect = AutoRect) =
  abi.initCanvasViewFields(canvas, frame)

proc newCanvasView*(frame: Rect = AutoRect): CanvasView =
  abi.newCanvasView(frame)

proc fill*(context: CanvasRenderingContext2D, fillRule = cfrNonZero) =
  abi.fill(context, fillRule)

proc arc*(
    context: CanvasRenderingContext2D,
    x, y, radius, startAngle, endAngle: float32,
    anticlockwise = false,
) =
  abi.arc(context, x, y, radius, startAngle, endAngle, anticlockwise)

proc ellipse*(
    context: CanvasRenderingContext2D,
    x, y, radiusX, radiusY, rotation, startAngle, endAngle: float32,
    anticlockwise = false,
) =
  abi.ellipse(
    context, x, y, radiusX, radiusY, rotation, startAngle, endAngle, anticlockwise
  )
