## NimKit defaults for procedures exposed by the shared library.

from ../core/types import rect, Rect, AutoRect, LayoutPriorityRequired
from ../view/layoutdsl import NamedSubview
import merenda_nimkit_abi as abi

export rect
export abi except
  newWindow, newView, newStackView, initStackViewFields, newButton, newCheckBox,
  newRadioButton, newTextField, newLabel, newTitleLabel, newStatusLabel, runWindow,
  contentLayoutGuide, pinEdges, initViewFields, addSubviews

const AllLayoutEdges* = {leTop, leLeft, leBottom, leRight}

type
  LayoutEdges* = set[LayoutEdge]
  ActionProc* = proc(sender: DynamicAgent) {.closure.}

proc newWindow*(
    title = "KNutella Window", frame: Rect = defaultWindowFrame(), transparent = false
): Window =
  abi.newWindow(title, frame, transparent)

proc initViewFields*(view: View, frame: Rect = AutoRect) =
  abi.initViewFields(view, frame)

proc newView*(frame: Rect = AutoRect): View =
  abi.newView(frame)

proc newView*(name: string, frame: Rect = AutoRect): View =
  abi.newView(name, frame)

proc initStackViewFields*(
    stack: StackView, orientation = laVertical, frame: Rect = AutoRect
) =
  abi.initStackViewFields(stack, orientation, frame)

proc newStackView*(orientation = laVertical, frame: Rect = AutoRect): StackView =
  abi.newStackView(orientation, frame)

proc newButton*(title = "Button", frame: Rect = AutoRect): Button =
  abi.newButton(title, frame)

proc newCheckBox*(title = "Check Box", frame: Rect = AutoRect): Button =
  abi.newCheckBox(title, frame)

proc newRadioButton*(title = "Radio", frame: Rect = AutoRect): Button =
  abi.newRadioButton(title, frame)

proc newTextField*(value = "", frame: Rect = AutoRect): TextField =
  abi.newTextField(value, frame)

proc newLabel*(value = "", style = lsBody, frame: Rect = AutoRect): Label =
  abi.newLabel(value, style, frame)

proc newTitleLabel*(value = "", frame: Rect = AutoRect): Label =
  abi.newTitleLabel(value, frame)

proc newStatusLabel*(value = "", frame: Rect = AutoRect): Label =
  abi.newStatusLabel(value, frame)

proc runWindow*(
    app: Application, window: Window, contentView: View, firstResponder: Responder = nil
) =
  abi.runWindow(app, window, contentView, firstResponder)

proc contentLayoutGuide*(view: View, insets = insets(0)): LayoutGuide =
  abi.contentLayoutGuide(view, insets)

proc pinEdges*(
    view: View,
    toGuide: LayoutGuide,
    insets = insets(0),
    edges = AllLayoutEdges,
    priority = LayoutPriorityRequired,
): seq[LayoutConstraint] {.discardable.} =
  abi.pinEdges(view, toGuide, insets, edges, priority)

proc pinEdges*(
    view, toView: View,
    insets = insets(0),
    edges = AllLayoutEdges,
    priority = LayoutPriorityRequired,
): seq[LayoutConstraint] {.discardable.} =
  abi.pinEdges(view, toView, insets, edges, priority)

proc addSubviews*(view: View, subviews: openArray[NamedSubview], override = false) =
  abi.addSubviews(view, subviews, override)
