## Concrete drawing operations for native consumers.
import ../../nimkit as kit
from figdraw import FigIdx

proc addText*(
    context: kit.DrawContext,
    rect: kit.Rect,
    text: string,
    color: kit.Color,
    alignment: kit.TextAlignment = kit.taLeft,
): FigIdx {.discardable.} =
  kit.addText(context, rect, text, color, alignment)
