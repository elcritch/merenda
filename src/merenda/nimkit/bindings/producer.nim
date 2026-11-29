## Binny's opaque records retain the actual NimKit objects. Their ownership
## hooks, constructors and widget operations all run in the producer.

import ../../nimkit as kit

type
  NativeApplication* = object
    value: kit.Application

  NativeWindow* = object
    value: kit.Window

  NativeView* = object
    value: kit.View

  NativeStackView* = object
    value: kit.StackView

  NativeLabel* = object
    value: kit.Label

  NativeButton* = object
    value: kit.Button

  NativeClosureTarget* = object
    value: kit.ClosureTarget

  NativeLayoutConstraint* = object
    value: kit.LayoutConstraint

proc sharedApplication*(): NativeApplication =
  NativeApplication(value: kit.sharedApplication())

proc newWindow*(title: string, frame: kit.Rect, transparent: bool): NativeWindow =
  NativeWindow(value: kit.newWindow(title, frame, transparent))

proc newView*(frame: kit.Rect): NativeView =
  NativeView(value: kit.newView(frame))

proc newStackView*(orientation: kit.LayoutAxis, frame: kit.Rect): NativeStackView =
  NativeStackView(value: kit.newStackView(orientation, frame))

proc newButton*(title: string, frame: kit.Rect): NativeButton =
  NativeButton(value: kit.newButton(title, frame))

proc newLabel*(value: string, style: kit.LabelStyle, frame: kit.Rect): NativeLabel =
  NativeLabel(value: kit.newLabel(value, style, frame))

proc asView*(view: NativeStackView): NativeView =
  NativeView(value: view.value)

proc asView*(view: NativeButton): NativeView =
  NativeView(value: view.value)

proc asView*(view: NativeLabel): NativeView =
  NativeView(value: view.value)

proc runWindow*(app: NativeApplication, window: NativeWindow, contentView: NativeView) =
  app.value.runWindow(window.value, contentView.value)

proc `spacing=`*(stack: NativeStackView, spacing: float32) =
  stack.value.spacing = spacing

proc `alignment=`*(stack: NativeStackView, alignment: kit.StackViewAlignment) =
  stack.value.alignment = alignment

proc addSubview*(view, child: NativeView) =
  view.value.addSubview(child.value)

proc addArrangedSubview*(stack: NativeStackView, child: NativeView) =
  stack.value.addArrangedSubview(child.value)

proc pinToContentGuide*(
    view, owner: NativeView,
    guideInsets, margins: kit.EdgeInsets,
    edges: set[kit.LayoutEdge],
    priority: kit.LayoutPriority,
): seq[NativeLayoutConstraint] =
  let guide = owner.value.contentLayoutGuide(guideInsets)
  for constraint in view.value.pinEdges(guide, margins, edges, priority):
    result.add NativeLayoutConstraint(value: constraint)

proc newClosureTarget*(name: string, callback: kit.ActionProc): NativeClosureTarget =
  NativeClosureTarget(value: kit.newActionTarget(kit.actionSelector(name), callback))

proc `target=`*(button: NativeButton, target: NativeClosureTarget) =
  button.value.target = target.value

proc setButtonAction*(button: NativeButton, name: string) =
  button.value.action = kit.actionSelector(name)

proc `text=`*(label: NativeLabel, text: string) =
  label.value.text = text

proc `title=`*(button: NativeButton, title: string) =
  button.value.title = title

proc state*(button: NativeButton): kit.ButtonState =
  button.value.state

proc `buttonType=`*(button: NativeButton, kind: kit.ButtonType) =
  button.value.buttonType = kind

proc `allowsMixedState=`*(button: NativeButton, enabled: bool) =
  button.value.allowsMixedState = enabled

proc newCheckBox*(title: string, frame: kit.Rect): NativeButton =
  NativeButton(value: kit.newCheckBox(title, frame))

proc newRadioButton*(title: string, frame: kit.Rect): NativeButton =
  NativeButton(value: kit.newRadioButton(title, frame))

proc `state=`*(button: NativeButton, state: kit.ButtonState) =
  button.value.state = state
