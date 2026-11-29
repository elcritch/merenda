## The canvas owns a drawing context supplied by the native drawing implementation.
from ./viewclasses import View

type
  CanvasContextStorage* = ref object of RootObj
  CanvasView* = ref object of View
    storage: CanvasContextStorage

func contextStorage*(canvas: CanvasView): CanvasContextStorage =
  canvas.storage

proc attachContext*(canvas: CanvasView, context: CanvasContextStorage) =
  canvas.storage = context
