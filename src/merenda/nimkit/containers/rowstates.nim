## Plain row state used by table delegates and drawing.
from ../core/types import WidgetState

type RowState* = object
  index*: int
  text*: string
  states*: set[WidgetState]
