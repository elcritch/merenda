## NimKit conveniences over the Binny-generated native ABI.

import bumpy
import merenda_nimkit_abi as abi

export bumpy.Rect, bumpy.rect
export
  abi.LayoutAxis, abi.LayoutEdge, abi.LayoutPriority, abi.EdgeInsets, abi.LabelStyle,
  abi.StackViewAlignment, abi.ButtonType, abi.ButtonState, abi.DynamicAgent,
  abi.sharedApplication, abi.runWindow, abi.addSubview, abi.`text=`, abi.`title=`,
  abi.`spacing=`, abi.`alignment=`, abi.`target=`, abi.`buttonType=`,
  abi.`allowsMixedState=`, abi.state, abi.`state=`

type
  Application* = abi.NativeApplication
  Window* = abi.NativeWindow
  View* = abi.NativeView
  StackView* = abi.NativeStackView
  Label* = abi.NativeLabel
  Button* = abi.NativeButton
  ClosureTarget* = abi.NativeClosureTarget
  LayoutConstraint* = abi.NativeLayoutConstraint
  LayoutEdges* = set[LayoutEdge]

  LayoutGuide* = object
    owner: View
    insets: EdgeInsets

  ActionProc* = proc(sender: DynamicAgent) {.closure.}

  ActionSelector* = object
    name*: string

const
  AutoMetric* = NaN.float32
  AutoRect* = Rect(x: AutoMetric, y: AutoMetric, w: AutoMetric, h: AutoMetric)
  AllLayoutEdges* = {leTop, leLeft, leBottom, leRight}
  LayoutPriorityRequired* = LayoutPriority(1000)

proc newWindow*(
    title = "KNutella Window", frame: Rect = AutoRect, transparent = false
): Window =
  abi.newWindow(title, frame, transparent)

proc newView*(frame: Rect = AutoRect): View =
  abi.newView(frame)

proc newStackView*(orientation = laVertical, frame: Rect = AutoRect): StackView =
  abi.newStackView(orientation, frame)

proc newButton*(title = "Button", frame: Rect = AutoRect): Button =
  abi.newButton(title, frame)

proc newCheckBox*(title = "Check Box", frame: Rect = AutoRect): Button =
  abi.newCheckBox(title, frame)

proc newRadioButton*(title = "Radio", frame: Rect = AutoRect): Button =
  abi.newRadioButton(title, frame)

proc newLabel*(value = "", style = lsBody, frame: Rect = AutoRect): Label =
  abi.newLabel(value, style, frame)

proc newTitleLabel*(value = "", frame: Rect = AutoRect): Label =
  newLabel(value, lsTitle, frame)

proc newStatusLabel*(value = "", frame: Rect = AutoRect): Label =
  newLabel(value, lsStatus, frame)

# Upcasts preserve the identity of the underlying NimKit view.
converter toView*(view: StackView): View =
  abi.asView(view)

converter toView*(view: Label): View =
  abi.asView(view)

converter toView*(view: Button): View =
  abi.asView(view)

proc addArrangedSubview*(stack: StackView, children: varargs[View]) =
  for child in children:
    abi.addArrangedSubview(stack, child)

func insets*(top, left, bottom, right: float32): EdgeInsets =
  EdgeInsets(top: top, left: left, bottom: bottom, right: right)

func insets*(vertical, horizontal: float32): EdgeInsets =
  insets(vertical, horizontal, vertical, horizontal)

func insets*(all: float32): EdgeInsets =
  insets(all, all, all, all)

proc contentLayoutGuide*(view: View, insets = insets(0)): LayoutGuide =
  LayoutGuide(owner: view, insets: insets)

proc pinEdges*(
    view: View,
    toGuide: LayoutGuide,
    insets = insets(0),
    edges = AllLayoutEdges,
    priority = LayoutPriorityRequired,
): seq[LayoutConstraint] {.discardable.} =
  abi.pinToContentGuide(view, toGuide.owner, toGuide.insets, insets, edges, priority)

proc actionSelector*(name: string): ActionSelector =
  ActionSelector(name: name)

proc newActionTarget*(action: ActionSelector, callback: ActionProc): ClosureTarget =
  abi.newClosureTarget(action.name, callback)

proc `action=`*(button: Button, action: ActionSelector) =
  abi.setButtonAction(button, action.name)
