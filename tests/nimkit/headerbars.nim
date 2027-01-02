import std/unittest

import sigils/selectors

import merenda/foundation/backrefs
import merenda/nimkit

type FixedItem = ref object of View
  size: Size

protocol FixedItemLayout of ViewLayoutProtocol:
  method layoutIntrinsicContentSize(view: FixedItem): IntrinsicSize =
    initIntrinsicSize(view.size)

proc newFixedItem(width, height: float32): FixedItem =
  result = FixedItem(size: initSize(width, height))
  initViewFields(result, rect(0, 0, width, height))
  discard result.withProtocol(FixedItemLayout)

func midX(r: Rect): float32 =
  r.x + r.w / 2

func midY(r: Rect): float32 =
  r.y + r.h / 2

proc laidOut(bar: HeaderBar, width = 400.0'f32): HeaderBar =
  bar.frame = rect(0, 0, width, bar.sizeThatFits().height)
  bar.layoutSubtreeIfNeeded()
  bar

suite "NimKit decoration layouts":
  test "GTK layouts give the window buttons at each end in order":
    let gnome = parseDecorationLayout("icon,menu:minimize,maximize,close")
    check gnome.start.len == 0
    check gnome.finish == @[wbkMinimize, wbkMaximize, wbkClose]

    let elementary = parseDecorationLayout("close:maximize")
    check elementary.start == @[wbkClose]
    check elementary.finish == @[wbkMaximize]

    let mac = parseDecorationLayout("close, minimize ,maximize:")
    check mac.start == @[wbkClose, wbkMinimize, wbkMaximize]
    check mac.finish.len == 0

  test "a layout without a colon puts every button at the end":
    check parseDecorationLayout("close").finish == @[wbkClose]
    check parseDecorationLayout("").finish.len == 0

suite "NimKit header bars":
  test "window buttons follow the layout, with views beside them":
    let
      bar = newHeaderBar("Notes", decorationLayout = "close:minimize,maximize")
      tool = newFixedItem(30, 20)
      menu = newFixedItem(28, 20)
    bar.addStartView(tool)
    bar.addEndView(menu)
    discard bar.laidOut()
    let buttons = bar.windowButtons()
    check buttons.len == 3
    let
      close = buttons[0].frame()
      minimize = buttons[1].frame()
      maximize = buttons[2].frame()
    check close.minX < tool.frame().minX
    check tool.frame().minX > close.maxX
    check maximize.maxX <= 400.0'f32
    check maximize.minX > minimize.maxX
    check menu.frame().maxX < minimize.minX
    check close.size.width == close.size.height
    # every item is centered on the bar's height
    for item in [close, tool.frame(), maximize, menu.frame()]:
      check abs(item.midY - bar.bounds().midY) <= 0.5'f32

  test "the title stays centered on the bar":
    let bar = newHeaderBar("Notes", decorationLayout = ":close")
    bar.addStartView(newFixedItem(60, 20))
    discard bar.laidOut()
    check abs(bar.titleLabel().frame().midX - 200.0'f32) <= 1.0'f32

  test "the title moves aside when the items at one end need its room":
    let bar = newHeaderBar("A title of some length", decorationLayout = ":close")
    let wide = newFixedItem(150, 20)
    bar.addStartView(wide)
    discard bar.laidOut(320)
    check bar.titleLabel().frame().minX > wide.frame().maxX

  test "window buttons can be hidden and brought back":
    let bar = newHeaderBar(decorationLayout = ":minimize,maximize,close")
    check bar.windowButtons().len == 3
    bar.showsWindowButtons = false
    check bar.windowButtons().len == 0
    bar.showsWindowButtons = true
    bar.decorationLayout = "close:"
    check bar.windowButtons().len == 1

  test "an empty subtitle hides the second line":
    let bar = newHeaderBar("Notes", "3 notes")
    check not bar.subtitleLabel().hidden
    bar.subtitle = ""
    check bar.subtitleLabel().hidden

  test "a double click on the bar maximizes and restores its window":
    let
      window = newWindow("Header", frame = rect(0, 0, 400, 300))
      root = newView(rect(0, 0, 400, 300))
      bar = newHeaderBar("Notes", decorationLayout = ":close")
    window.styleMask = {wsmClosable, wsmResizable}
    root.addSubview(bar)
    window.setContentView(root)
    discard bar.laidOut()
    let empty = initPoint(120, bar.frame().midY)
    check not window.isZoomed()
    check window.mouseDownAt(empty, clickCount = 2)
    check window.isZoomed()
    check window.mouseDownAt(empty, clickCount = 2)
    check not window.isZoomed()

  test "moving and removing a header item releases the old slot":
    let bar = newHeaderBar(decorationLayout = ":")
    var weakItem: BackRef[View]
    block:
      let item = newView()
      weakItem.target = item
      bar.addStartView(item)
      bar.addEndView(item)
      check bar.startViews().len == 0
      check bar.endViews() == @[item]
      item.removeFromSuperview()
    check bar.endViews().len == 0
    check weakItem.isNil
