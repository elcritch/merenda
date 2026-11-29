## Shared drawing selectors and Nim defaults for dynlib clients.
import sigils/selectors
from figdraw/figbasics import ZLevel
import merenda_nimkit_abi as abi
from ../core/types import Rect, Color

export ZLevel
include ../core/private/viewdrawing

proc addText*(
    context: DrawContext,
    rect: Rect,
    text: string,
    color: Color,
    alignment = abi.TextAlignment.taLeft,
): FigIdx {.discardable.} =
  abi.addText(context, rect, text, color, alignment)
