import sigils/cloneutils
import std/[unicode, unittest]

when defined(macosx):
  import std/[monotimes, os, times]

  import darwin/app_kit/[nsapplication, nsevent, nseventmask, nsmenu, nswindow]
  import darwin/foundation/[nsarray, nsautoreleasepool, nsdate, nsrunloop, nsstring]
  import darwin/objc/runtime
  import merenda/nimkit/controls/nativemenus as nativeMenus
  import merenda/foundation/mainthreadwork

import figdraw
import sigils/selectors

import merenda/foundation/backrefs
import merenda/nimkit
import ./fixtures/vieworder

when defined(macosx):
  proc submenu(item: NSMenuItem): NSMenu {.objc: "submenu".}
  proc delegate(menu: NSMenu): NSObject {.objc: "delegate".}
  proc cocoaMenuWillOpen(delegate: NSObject, menu: NSMenu) {.objc: "menuWillOpen:".}
  proc action(item: NSMenuItem): SEL {.objc: "action".}
  proc target(item: NSMenuItem): ID {.objc: "target".}
  proc state(item: NSMenuItem): NSInteger {.objc: "state".}
  proc isEnabled(item: NSMenuItem): BOOL {.objc: "isEnabled".}
  proc keyEquivalentModifierMask(
    item: NSMenuItem
  ): NSEventModifierFlags {.objc: "keyEquivalentModifierMask".}

  proc windows(application: NSApplication): NSArray[NSWindow] {.objc: "windows".}

  proc objc_initWeak(location: ptr pointer, value: pointer): pointer {.importc, cdecl.}
  proc objc_destroyWeak(location: ptr pointer) {.importc, cdecl.}

  proc pollCocoaMenuEvents() =
    let pool = NSAutoreleasePool.alloc().init()
    defer:
      pool.drain()
    let application = NSApplication.sharedApplication()
    while true:
      let event = application.nextEventMatchingMask(
        NSEventMaskAny, NSDate.distantPast, NSDefaultRunLoopMode, true
      )
      if event.isNil:
        break
      application.sendEvent(event)

func center(rect: Rect): Point =
  initPoint(
    rect.origin.x + rect.size.width / 2.0'f32,
    rect.origin.y + rect.size.height / 2.0'f32,
  )

proc renderedText(node: Fig): string =
  for glyphIndex in 0 ..< node.textLayout.glyphCount():
    result.add node.textLayout.displayRune(glyphIndex)

type ContextSpyView = ref object of View
  rightDownCount: int
  handlesRightDown: bool
  actionCount: int

type MenuModelSpy = ref object of Responder
  allow: bool
  events: seq[string]

type GrowingMenuDelegate = ref object of Responder
  item: MenuItem

protocol GrowingMenuDelegateHooks of MenuDelegateProtocol:
  method menuWillOpen(delegate: GrowingMenuDelegate, menu: DynamicAgent) =
    discard menu
    delegate.item.title = "A substantially wider submenu choice"

protocol ContextSpyActionProtocol:
  method contextSpyAction*(args: ActionArgs) {.optional.}

protocol ContextSpyEvents of ResponderEventProtocol:
  method rightMouseDown(spy: ContextSpyView, event: MouseEvent): bool =
    discard event
    inc spy.rightDownCount
    spy.handlesRightDown

protocol ContextSpyActions of ContextSpyActionProtocol:
  method contextSpyAction(spy: ContextSpyView, args: ActionArgs) =
    discard args
    inc spy.actionCount

protocol MenuModelSpyActionProtocol:
  method menuModelSpyAction*(args: ActionArgs) {.optional.}

protocol MenuModelSpyActions of MenuModelSpyActionProtocol:
  method menuModelSpyAction(spy: MenuModelSpy, args: ActionArgs) =
    discard args
    spy.events.add "action"

protocol MenuModelSpyValidation of UserInterfaceValidations:
  method validateUserInterfaceItem(spy: MenuModelSpy, args: ValidationArgs): bool =
    let item = MenuItem(args.item)
    spy.events.add "validate:" & item.identifier()
    item.state = bsOn
    item.subtitle = "validated"
    spy.allow

protocol MenuModelSpyMenuEvents from MenuModelSpy:
  includes MenuEvents

  proc menuItemDidActivate(
      spy: MenuModelSpy, sender: DynamicAgent, identifier: string
  ) {.slot.} =
    discard sender
    spy.events.add "activate:" & identifier

proc newContextSpyView(frame: Rect): ContextSpyView =
  result = ContextSpyView()
  initViewFields(result, frame)
  discard result.withProtocol(ContextSpyEvents)
  discard result.withProtocol(ContextSpyActions)

proc newMenuModelSpy(allow = true): MenuModelSpy =
  result = MenuModelSpy(allow: allow)
  initResponder(result)
  discard result.withProto()
  discard result.withProtocol(MenuModelSpyActions)
  discard result.withProtocol(MenuModelSpyValidation)

type PopupTestHost = ref object of Responder
  titles: seq[string]
  markedIndex: int
  markedState: ButtonState
  closes: int

protocol TestPopupDataSource of PopupListDataSource:
  method totalCount(host: PopupTestHost, popupList: PopupListView): int =
    host.titles.len

  method rowAtIndex(
      host: PopupTestHost, popupList: PopupListView, index: int
  ): PopupListItem =
    PopupListItem(text: host.titles[index])

  method stateForItem(
      host: PopupTestHost, popupList: PopupListView, index: int
  ): ButtonState =
    if index == host.markedIndex: host.markedState else: bsOff

protocol TestPopupDelegate of PopupListDelegate:
  method dismissList(host: PopupTestHost, popupList: PopupListView) =
    inc host.closes

suite "nimkit menus":
  test "mutable menu items change menu bar intrinsic size without a reload":
    let menu = newMenu("Bar")
    let item = newMenuItem("Short")
    discard menu.add(item)
    let bar = newMenuBar(menu)
    let before = bar.resolvedIntrinsicContentSize()
    item.title = "A considerably longer menu title for intrinsic measurement"
    check bar.resolvedIntrinsicContentSize().width > before.width

  test "cloning nested menu models preserves retained callback targets":
    let action = actionSelector("test.nestedModelCallback")
    var calls = 0
    proc callback(sender: DynamicAgent) =
      discard sender
      inc calls

    var copied: MenuItemModel
    block:
      let child = initMenuItemModel(
        title = "Run", action = action, target = newActionTarget(action, callback)
      )
      let parent = initMenuItemModel(title = "Parent", children = [child])
      copied = clone(parent)
    require copied.children.len == 1
    let item = newMenuItem(copied.children[0])
    check item.perform(nil)
    check calls == 1

  test "MenuItemModel clones preserve zeroing targets and independent assignment":
    var model = initMenuItemModel(target = nil)
    var copied: MenuItemModel
    block:
      let target = newResponder()
      model.target = DynamicAgent(target)
      copied = clone(model)
      check copied.target() == DynamicAgent(target)
      model.target = nil
      check model.target().isNil
      check copied.target() == DynamicAgent(target)
    check copied.target().isNil

  test "menu model round trip retains callback action targets":
    let
      menu = newMenu("Actions")
      action = actionSelector("test.modelCallback")
    var calls = 0
    block:
      let item = newMenuItem("Run", action)
      item.target = newActionTarget(action) do(sender: DynamicAgent):
        discard sender
        inc calls
      discard menu.add(item)
    menu.itemModels = menu.itemModels()
    require menu.items().len == 1
    check menu.items()[0].perform(nil)
    check calls == 1
    menu.reloadData()
    check menu.items()[0].perform(nil)
    check calls == 2

  test "menu model retains inline callback action target":
    let action = actionSelector("test.inlineModelCallback")
    var calls = 0
    proc callback(sender: DynamicAgent) =
      discard sender
      inc calls

    var item: MenuItem
    block:
      let model = initMenuItemModel(
        title = "Run", action = action, target = newActionTarget(action, callback)
      )
      item = newMenuItem(model)
    check item.perform(nil)
    check calls == 1

  test "menu models do not retain their action targets":
    var model: MenuItemModel
    block:
      let target = newResponder()
      model = initMenuItemModel(title = "Run", target = target)
      check model.target() == DynamicAgent(target)
    check model.target().isNil

  test "menu item does not retain an ordinary responder target":
    let item = newMenuItem("Run")
    block:
      let target = newResponder()
      item.target = target
      check item.target() == DynamicAgent(target)
    check item.target().isNil

  test "action handler is retained until the menu target is replaced":
    let
      item = newMenuItem("Run")
      action = actionSelector("test.menu.handler")
    var calls = 0
    var previous: BackRef[Responder]
    block:
      item.target = newActionTarget(action) do(sender: DynamicAgent):
        check sender == DynamicAgent(item)
        inc calls
      item.action = action
      previous.target = Responder(item.target())
    check item.perform(nil)
    check calls == 1
    item.target = DynamicAgent(nil)
    check previous.isNil

  test "a popup with a primary action separates the title from its menu arrow":
    let
      window = newWindow("Split action", frame = rect(0, 0, 400, 300))
      root = newView(frame = rect(0, 0, 400, 300))
      menu = newMenu("Actions")
      button = newPopupMenuButton("Send", menu, rect(8, 8, 120, 28))
    defer:
      window.close()
    var sent = 0
    button.action = actionSelector("sendPrimary")
    button.target = newActionTarget(button.action()) do(sender: DynamicAgent):
      inc sent
    discard menu.add(newMenuItem("Queue"))
    button.popupPresentation = ppInline
    root.addSubview(button)
    window.setContentView(root)
    for x in [20, 115]:
      let event = MouseEvent(button: mbPrimary, location: initPoint(x.float32, 12))
      require button.mouseDown(event)
      require button.mouseUp(event)
      check sent == 1
      check button.popupOpen() == (x == 115)
    button.closePopup()
    require button.keyDown(KeyEvent(key: keyEnter))
    check sent == 2
    require button.keyDown(KeyEvent(key: keyArrowDown))
    check button.popupOpen()

  test "open inline menus receive arrows and Enter before the focused view":
    let
      window = newWindow("Menu keyboard routing", frame = rect(0, 0, 400, 300))
      root = newView(frame = rect(0, 0, 400, 300))
      underlying = newView(frame = rect(200, 100, 100, 100))
      menu = newMenu("Actions")
      childMenu = newMenu("More")
      button = newPopupMenuButton("Actions", menu, rect(8, 8, 100, 24))
      first = newMenuItem("Run", actionSelector("runMenuTest"))
      disabled = newMenuItem("Disabled")
      more = newMenuItem("More")
    defer:
      window.close()
    var underlyingKeys, activations: int
    underlying.focusable = true
    discard underlying.addMethod(
      keyDown(),
      proc(_: View, event: KeyEvent): bool =
        discard event
        inc underlyingKeys
        true,
    )
    first.target = newActionTarget(
      first.action(),
      proc(_: DynamicAgent) =
        inc activations
      ,
    )
    first.validates = false
    disabled.enabled = false
    more.submenu = childMenu
    discard childMenu.add(newMenuItem("Child one"))
    discard childMenu.add(newMenuItem("Child two"))
    discard menu.add(first)
    discard menu.addSeparator()
    discard menu.add(disabled)
    discard menu.add(more)
    button.popupPresentation = ppInline
    root.addSubview(button)
    root.addSubview(underlying)
    window.setContentView(root)
    require window.makeFirstResponder(underlying)
    button.openPopup()
    require button.popupOpen()
    check button.highlightedIndex() == 0

    check window.dispatchKeyDown(KeyEvent(key: keyArrowDown))
    check button.highlightedIndex() == 3
    check window.dispatchKeyDown(KeyEvent(key: keyArrowRight))
    let child = button.activeSubmenuButton()
    require not child.isNil
    check window.dispatchKeyDown(KeyEvent(key: keyArrowDown))
    check child.highlightedIndex() == 1
    check window.dispatchKeyDown(KeyEvent(key: keyArrowLeft))
    check button.activeSubmenuButton().isNil
    check window.dispatchKeyDown(KeyEvent(key: keyArrowUp))
    check button.highlightedIndex() == 0
    check window.dispatchKeyDown(KeyEvent(key: keyEnter))
    check activations == 1
    check not button.popupOpen()
    check underlyingKeys == 0

  test "menubar arrows follow visible menu order through repeated wraps":
    let
      window = newWindow("Menu order", frame = rect(0, 0, 500, 300))
      mainMenu = newMenu("Main")
    defer:
      window.close()
    for title in ["Kosmo", "File", "Edit", "Window", "Help"]:
      let item = newMenuItem(title)
      item.submenu = newMenu(title)
      discard item.submenu().add(newMenuItem(title & " command"))
      discard mainMenu.add(item)
    let root = newMenuRootView(mainMenu, newView(), rect(0, 0, 500, 300))
    window.setContentView(root)
    root.layoutSubtreeIfNeeded()
    var buttons: seq[PopupMenuButton]
    for view in root.menuBar().subviews():
      buttons.add PopupMenuButton(view)
      buttons[^1].popupPresentation = ppInline
    require buttons.len == 5
    require window.makeFirstResponder(buttons[0])
    buttons[0].openPopup()
    for step in 1 .. buttons.len * 3:
      require window.dispatchKeyDown(KeyEvent(key: keyArrowRight))
      for index, button in buttons:
        check button.popupOpen() == (index == step mod buttons.len)
    for step in 1 .. buttons.len * 3:
      require window.dispatchKeyDown(KeyEvent(key: keyArrowLeft))
      for index, button in buttons:
        check button.popupOpen() ==
          (index == (buttons.len - step mod buttons.len) mod buttons.len)
    check window.dispatchKeyDown(KeyEvent(key: keyEscape))
    check not window.hasActiveTransientSession()

  test "menubar arrows keep closed menus closed while moving the highlight":
    let
      window = newWindow("Closed menu arrows", frame = rect(0, 0, 500, 300))
      mainMenu = newMenu("Main")
    defer:
      window.close()
    for title in ["Kosmo", "File", "Edit"]:
      let item = newMenuItem(title)
      item.submenu = newMenu(title)
      discard item.submenu().add(newMenuItem(title & " command"))
      discard mainMenu.add(item)
    let root = newMenuRootView(mainMenu, newView(), rect(0, 0, 500, 300))
    window.setContentView(root)
    root.layoutSubtreeIfNeeded()
    var buttons: seq[PopupMenuButton]
    for view in root.menuBar().subviews():
      buttons.add PopupMenuButton(view)
      buttons[^1].popupPresentation = ppInline
    require buttons.len == 3
    require window.makeFirstResponder(buttons[0], focusVisible = true)

    # Arrows move the highlight without opening any menu.
    require window.dispatchKeyDown(KeyEvent(key: keyArrowRight))
    check window.firstResponder == buttons[1]
    for button in buttons:
      check not button.popupOpen()
    require window.dispatchKeyDown(KeyEvent(key: keyArrowLeft))
    check window.firstResponder == buttons[0]
    require window.dispatchKeyDown(KeyEvent(key: keyArrowLeft))
    check window.firstResponder == buttons[2]
    for button in buttons:
      check not button.popupOpen()

    # An open menu still travels: arrows open the next menu.
    buttons[0].openPopup()
    require buttons[0].popupOpen()
    require window.dispatchKeyDown(KeyEvent(key: keyArrowRight))
    check not buttons[0].popupOpen()
    check buttons[1].popupOpen()
    check window.firstResponder == buttons[1]

    check window.dispatchKeyDown(KeyEvent(key: keyEscape))
    check not window.hasActiveTransientSession()

  test "keyboard tab closes the popup and moves key focus":
    let
      window = newWindow("Menu bar tab", frame = rect(0, 0, 320, 200))
      root = newView(frame = rect(0, 0, 320, 200))
      menu = newMenu("Bar")
      first = newMenu("First")
      second = newMenu("Second")
      items = @[newMenuItem("First"), newMenuItem("Second")]

    items[0].submenu = first
    items[1].submenu = second
    for sub in [first, second]:
      discard sub.add(newMenuItem("One"))
    discard menu.add(items[0])
    discard menu.add(items[1])
    let menuBar = newMenuBar(menu, rect(0, 0, 320, 28))
    root.addSubview(menuBar)
    window.setContentView(root)
    root.layoutSubtreeIfNeeded()

    require menuBar.subviews().len == 2
    let
      firstButton = PopupMenuButton(menuBar.subviews()[0])
      secondButton = PopupMenuButton(menuBar.subviews()[1])

    check window.makeFirstResponder(firstButton, focusVisible = true)
    firstButton.openPopup()
    check firstButton.popupOpen()

    check window.dispatchKeyDown(KeyEvent(key: keyTab))
    check not firstButton.popupOpen()
    check window.firstResponder == secondButton

    check window.dispatchKeyDown(KeyEvent(key: keyTab, modifiers: {kmShift}))
    check window.firstResponder == firstButton

  test "keyboard tab closes an open menu without reaching the focused view":
    let
      window = newWindow("Menu tab routing", frame = rect(0, 0, 400, 300))
      root = newView(frame = rect(0, 0, 400, 300))
      underlying = newView(frame = rect(200, 100, 100, 100))
      menu = newMenu("Actions")
      button = newPopupMenuButton("Actions", menu, rect(8, 8, 100, 24))
    defer:
      window.close()
    var underlyingKeys = 0
    underlying.focusable = true
    discard underlying.addMethod(
      keyDown(),
      proc(_: View, event: KeyEvent): bool =
        discard event
        inc underlyingKeys
        true,
    )
    discard menu.add(newMenuItem("One"))
    discard menu.add(newMenuItem("Two"))
    button.popupPresentation = ppInline
    root.addSubview(button)
    root.addSubview(underlying)
    window.setContentView(root)
    root.layoutSubtreeIfNeeded()
    require window.makeFirstResponder(underlying)
    button.openPopup()
    require button.popupOpen()

    check window.dispatchKeyDown(KeyEvent(key: keyTab))
    check not button.popupOpen()
    check not window.hasActiveTransientSession()
    check underlyingKeys == 0

  test "keyboard tab cycles through the menu bar and past it":
    let
      window = newWindow("Menu bar tab cycle", frame = rect(0, 0, 400, 200))
      root = newView(frame = rect(0, 0, 400, 200))
      menu = newMenu("Bar")
      first = newMenu("First")
      second = newMenu("Second")
      third = newMenu("Third")
      items = @[newMenuItem("First"), newMenuItem("Second"), newMenuItem("Third")]

    items[0].submenu = first
    items[1].submenu = second
    items[2].submenu = third
    for sub in [first, second, third]:
      discard sub.add(newMenuItem("One"))
    discard menu.add(items[0])
    discard menu.add(items[1])
    discard menu.add(items[2])
    let menuBar = newMenuBar(menu, rect(0, 0, 400, 28))
    root.addSubview(menuBar)
    let after = newView(frame = rect(8, 40, 200, 24))
    after.focusable = true
    root.addSubview(after)
    window.setContentView(root)
    root.layoutSubtreeIfNeeded()

    require menuBar.subviews().len == 3
    let
      firstButton = PopupMenuButton(menuBar.subviews()[0])
      secondButton = PopupMenuButton(menuBar.subviews()[1])
      thirdButton = PopupMenuButton(menuBar.subviews()[2])

    check window.makeFirstResponder(firstButton, focusVisible = true)
    firstButton.openPopup()
    check firstButton.popupOpen()

    check window.dispatchKeyDown(KeyEvent(key: keyTab))
    check not firstButton.popupOpen()
    check window.firstResponder == secondButton

    check window.dispatchKeyDown(KeyEvent(key: keyTab))
    check window.firstResponder == thirdButton

    check window.dispatchKeyDown(KeyEvent(key: keyTab))
    check window.firstResponder == after

    check window.dispatchKeyDown(KeyEvent(key: keyTab, modifiers: {kmShift}))
    check window.firstResponder == thirdButton

  test "keyboard tab opens the next menu bar menu like arrows":
    let
      window = newWindow("Menu bar tab autopen", frame = rect(0, 0, 400, 200))
      root = newView(frame = rect(0, 0, 400, 200))
      menu = newMenu("Bar")
      first = newMenu("First")
      second = newMenu("Second")
      third = newMenu("Third")
      items = @[newMenuItem("First"), newMenuItem("Second"), newMenuItem("Third")]

    items[0].submenu = first
    items[1].submenu = second
    items[2].submenu = third
    for sub in [first, second, third]:
      discard sub.add(newMenuItem("One"))
    discard menu.add(items[0])
    discard menu.add(items[1])
    discard menu.add(items[2])
    let menuBar = newMenuBar(menu, rect(0, 0, 400, 28))
    root.addSubview(menuBar)
    window.setContentView(root)
    root.layoutSubtreeIfNeeded()

    require menuBar.subviews().len == 3
    let
      firstButton = PopupMenuButton(menuBar.subviews()[0])
      secondButton = PopupMenuButton(menuBar.subviews()[1])
      thirdButton = PopupMenuButton(menuBar.subviews()[2])

    check window.makeFirstResponder(firstButton, focusVisible = true)
    firstButton.openPopup()
    check firstButton.popupOpen()

    check window.dispatchKeyDown(KeyEvent(key: keyTab))
    check not firstButton.popupOpen()
    check secondButton.popupOpen()
    check window.firstResponder == secondButton

    check window.dispatchKeyDown(KeyEvent(key: keyTab))
    check not secondButton.popupOpen()
    check thirdButton.popupOpen()

    check window.dispatchKeyDown(KeyEvent(key: keyTab, modifiers: {kmShift}))
    check not thirdButton.popupOpen()
    check secondButton.popupOpen()
    check window.firstResponder == secondButton

  test "tabbing into the menu bar marks the focused button focus visible":
    let
      window = newWindow("Menu bar tab focus", frame = rect(0, 0, 400, 200))
      root = newView(frame = rect(0, 0, 400, 200))
      menu = newMenu("Bar")
      first = newMenu("First")
      second = newMenu("Second")
      items = @[newMenuItem("First"), newMenuItem("Second")]

    items[0].submenu = first
    items[1].submenu = second
    for sub in [first, second]:
      discard sub.add(newMenuItem("One"))
    discard menu.add(items[0])
    discard menu.add(items[1])
    let menuBar = newMenuBar(menu, rect(0, 0, 400, 28))
    root.addSubview(menuBar)
    let before = newView(frame = rect(8, 40, 200, 24))
    before.focusable = true
    root.addSubview(before)
    window.setContentView(root)
    root.layoutSubtreeIfNeeded()

    require menuBar.subviews().len == 2
    let
      firstButton = PopupMenuButton(menuBar.subviews()[0])
      secondButton = PopupMenuButton(menuBar.subviews()[1])

    check window.makeFirstResponder(before, focusVisible = true)
    check not firstButton.isFocusVisible
    check not secondButton.isFocusVisible

    check window.dispatchKeyDown(KeyEvent(key: keyTab))
    check window.firstResponder == firstButton
    check firstButton.isFocusVisible
    check not firstButton.popupOpen()
    check not secondButton.isFocusVisible

  test "arrow navigation moves the key focus ring with the menu":
    let
      window = newWindow("Menu bar arrow focus", frame = rect(0, 0, 400, 200))
      root = newView(frame = rect(0, 0, 400, 200))
      menu = newMenu("Bar")
      first = newMenu("First")
      second = newMenu("Second")
      third = newMenu("Third")
      items = @[newMenuItem("First"), newMenuItem("Second"), newMenuItem("Third")]

    items[0].submenu = first
    items[1].submenu = second
    items[2].submenu = third
    for sub in [first, second, third]:
      discard sub.add(newMenuItem("One"))
    discard menu.add(items[0])
    discard menu.add(items[1])
    discard menu.add(items[2])
    let menuBar = newMenuBar(menu, rect(0, 0, 400, 28))
    root.addSubview(menuBar)
    window.setContentView(root)
    root.layoutSubtreeIfNeeded()

    require menuBar.subviews().len == 3
    let
      firstButton = PopupMenuButton(menuBar.subviews()[0])
      secondButton = PopupMenuButton(menuBar.subviews()[1])
      thirdButton = PopupMenuButton(menuBar.subviews()[2])

    check window.makeFirstResponder(firstButton, focusVisible = true)
    firstButton.openPopup()
    check firstButton.popupOpen()

    check window.dispatchKeyDown(KeyEvent(key: keyArrowRight))
    check not firstButton.popupOpen()
    check secondButton.popupOpen()
    check window.firstResponder == secondButton
    check secondButton.isFocusVisible
    check not firstButton.isFocusVisible

    check window.dispatchKeyDown(KeyEvent(key: keyArrowRight))
    check not secondButton.popupOpen()
    check thirdButton.popupOpen()
    check window.firstResponder == thirdButton
    check thirdButton.isFocusVisible
    check not secondButton.isFocusVisible

    check window.dispatchKeyDown(KeyEvent(key: keyArrowLeft))
    check not thirdButton.popupOpen()
    check secondButton.popupOpen()
    check window.firstResponder == secondButton
    check secondButton.isFocusVisible
    check not thirdButton.isFocusVisible

  test "shortcut checks preserve unchanged window menu entries":
    let
      app = newApplication()
      first = newWindow("First")
      second = newWindow("Second")
    app.installStandardMainMenu()
    defer:
      first.close()
      second.close()
      app.mainMenu = nil
    app.addWindow(first)
    app.addWindow(second)
    app.setMainWindow(first)
    let
      windowsMenu = app.windowsMenu()
      firstItem = windowsMenu.items()[^2]
      secondItem = windowsMenu.items()[^1]
    when defined(macosx):
      let nativeMenu = NSApplication.sharedApplication().mainMenu()
      discard nativeMenu.retain()
      defer:
        nativeMenu.release()
    for _ in 0 ..< 20:
      check not app.performMenuKeyEquivalent(KeyEvent(key: keyArrowRight))
    check windowsMenu.items()[^2] == firstItem
    check windowsMenu.items()[^1] == secondItem
    when defined(macosx):
      check NSApplication.sharedApplication().mainMenu() == nativeMenu

    second.title = "Renamed"
    app.updateWindowsMenu()
    check windowsMenu.items()[^1].title() == "Renamed"
    app.setMainWindow(second)
    check windowsMenu.items()[^2].state() == bsOff
    check windowsMenu.items()[^1].state() == bsOn
    discard windowsMenu.delete(windowsMenu.items()[^1])
    app.updateWindowsMenu()
    check windowsMenu.items()[^1].representedObject() == DynamicAgent(second)
    second.close()
    app.updateWindowsMenu()
    check windowsMenu.items()[^1].representedObject() == DynamicAgent(first)

  when defined(macosx):
    test "only menus in the native main menu reinstall it":
      let app = newApplication()
      app.installStandardMainMenu()
      defer:
        app.mainMenu = nil
      let application = NSApplication.sharedApplication()
      let installed = application.mainMenu()
      # Retain the root so a replacement cannot reuse its address.
      discard installed.retain()
      defer:
        installed.release()

      let
        popup = newMenu("Branches")
        branch = popup.add("main")
        actions = newMenu("Branch Actions")
      branch.optionSubmenu = actions
      discard actions.add("Switch to Branch")
      branch.state = bsOn
      popup.clear()
      check application.mainMenu() == installed

      var submenu: Menu
      for item in app.mainMenu().items():
        if not item.submenu().isNil:
          submenu = item.submenu()
          break
      require not submenu.isNil
      discard submenu.add("Added")
      check application.mainMenu() != installed

    test "replaced native menu items are released between event polls":
      # Keep an outer pool alive: event-poll pools cannot drain objects created
      # before them, including AppKit's temporary references to retired menus.
      let outerPool = NSAutoreleasePool.alloc().init()
      defer:
        outerPool.drain()
      let application = NSApplication.sharedApplication()
      application.finishLaunching()
      var rootIdentity, childIdentity: int
      let
        child = nativeMenus.NativeMenuDescription(
          identity: addr childIdentity,
          title: "File",
          items:
            @[nativeMenus.NativeMenuItemDescription(title: "Action", enabled: true)],
        )
        menu = nativeMenus.NativeMenuDescription(
          identity: addr rootIdentity,
          title: "Main",
          items: @[
            nativeMenus.NativeMenuItemDescription(
              title: "File", enabled: true, submenu: child
            )
          ],
        )
      var retiredItems: array[20, pointer]
      defer:
        nativeMenus.installNativeMenus(nil, nil, nil)
        for item in retiredItems.mitems:
          objc_destroyWeak(addr item)
      for index in 0 ..< retiredItems.len:
        pollCocoaMenuEvents()
        nativeMenus.installNativeMenus(menu, nil, nil)
        discard objc_initWeak(
          addr retiredItems[index],
          cast[pointer](application.mainMenu().itemAtIndex(0).submenu().itemAtIndex(0)),
        )
        require not retiredItems[index].isNil
      nativeMenus.installNativeMenus(nil, nil, nil)

      let deadline = getMonoTime() + initDuration(seconds = 2)
      while retiredItems != default(typeof(retiredItems)) and getMonoTime() < deadline:
        pollCocoaMenuEvents()
        if retiredItems != default(typeof(retiredItems)):
          sleep(1)
      check retiredItems == default(typeof(retiredItems))

    test "application frame work drains autoreleased Cocoa objects":
      let outerPool = NSAutoreleasePool.alloc().init()
      defer:
        outerPool.drain()
      let app = newApplication()
      var observed: pointer
      defer:
        objc_destroyWeak(addr observed)
        app.mainMenu = nil
      var executed: bool
      scheduleMainThreadWork(
        proc(): bool =
          let temporary = NSObject.alloc().init().autorelease()
          discard objc_initWeak(addr observed, cast[pointer](temporary))
          check not observed.isNil
          executed = true
      )
      discard app.runForFrames(1)
      check executed
      check observed.isNil

    test "standard About panel accepts linked attributed credits":
      let application = NSApplication.sharedApplication()
      var existingWindows: seq[pointer]
      for window in application.windows():
        existingWindows.add cast[pointer](window)

      nativeMenus.showStandardAboutPanel(
        "NimKit Test",
        "1.0",
        "test-build",
        "NimKit test credits\nProject page",
        [
          nativeMenus.AboutPanelLink(
            text: "Project page", url: "https://example.test/nimkit"
          )
        ],
      )

      let currentWindows = application.windows()
      check currentWindows.len > existingWindows.len
      for window in currentWindows:
        if cast[pointer](window) notin existingWindows:
          window.close()

    test "application main menus use the native macOS menu bar":
      let
        app = newApplication()
        mainMenu = newMenu("Main")
        fileMenu = newMenu("File")
        fileItem = newMenuItem("File")
        target = newMenuModelSpy()
        runAction = actionSelector("menuModelSpyAction")
        runItem = newMenuItem("Run", runAction, "r", {kmCommand, kmShift})
        resetAction = actionSelector("nativeMenuReset")
        resetItem = newMenuItem("Reset", resetAction)

      var resetCount = 0
      runItem.target = target
      resetItem.target = newActionTarget(resetAction) do(sender: DynamicAgent):
        discard sender
        inc resetCount
      fileItem.submenu = fileMenu
      discard fileMenu.add(runItem)
      discard fileMenu.add(resetItem)
      discard fileMenu.addSeparator()
      discard mainMenu.add(fileItem)
      app.mainMenu = mainMenu

      let application = NSApplication.sharedApplication()
      check app.mainMenuPresentation == mmpAutomatic
      check app.usesNativeMainMenu()
      app.mainMenuPresentation = mmpInWindow
      check not app.usesNativeMainMenu()
      check application.mainMenu().isNil
      app.mainMenuPresentation = mmpNative
      check app.usesNativeMainMenu()

      let
        menuRoot = newMenuRootView(mainMenu, newView())
        menuBar = menuRoot.menuBar()
        window = newWindow("Menu bar presentation", frame = rect(0, 0, 200, 120))
      check menuBar.hidden()
      window.setContentView(menuRoot)
      app.addWindow(window)
      app.mainMenuPresentation = mmpInWindow
      check not menuBar.hidden()
      app.mainMenuPresentation = mmpNative
      check menuBar.hidden()

      var nativeMainMenu = application.mainMenu()
      check not nativeMainMenu.isNil
      check nativeMainMenu.numberOfItems() == 1
      var nativeFileItem = nativeMainMenu.itemAtIndex(0)
      check $nativeFileItem.title() == "File"
      var nativeFileMenu = nativeFileItem.submenu()
      check not nativeFileMenu.isNil
      check nativeFileMenu.numberOfItems() == 3
      var nativeRunItem = nativeFileMenu.itemAtIndex(0)
      check $nativeRunItem.title() == "Run"
      check $nativeRunItem.keyEquivalent() == "r"
      check uint(nativeRunItem.keyEquivalentModifierMask()) ==
        (uint(NSEventModifierFlagCommand) or uint(NSEventModifierFlagShift))
      check nativeRunItem.state() == 0
      check nativeFileMenu.itemAtIndex(2).isSeparatorItem()

      nativeFileMenu.delegate().cocoaMenuWillOpen(nativeFileMenu)
      nativeRunItem = nativeFileMenu.itemAtIndex(0)
      check target.events == @["validate:"]
      check nativeRunItem.state() == 1

      runItem.title = "Run Again"
      runItem.enabled = false
      nativeMainMenu = application.mainMenu()
      nativeFileItem = nativeMainMenu.itemAtIndex(0)
      nativeFileMenu = nativeFileItem.submenu()
      nativeRunItem = nativeFileMenu.itemAtIndex(0)
      check $nativeRunItem.title() == "Run Again"
      check not nativeRunItem.isEnabled()

      runItem.enabled = true
      nativeMainMenu = application.mainMenu()
      nativeFileMenu = nativeMainMenu.itemAtIndex(0).submenu()
      nativeRunItem = nativeFileMenu.itemAtIndex(0)
      check application.sendAction(
        nativeRunItem.action(), nativeRunItem.target(), cast[ID](nativeRunItem)
      )
      check target.events == @["validate:", "validate:", "action"]
      nativeMainMenu = application.mainMenu()
      nativeFileMenu = nativeMainMenu.itemAtIndex(0).submenu()
      let nativeResetItem = nativeFileMenu.itemAtIndex(1)
      check application.sendAction(
        nativeResetItem.action(), nativeResetItem.target(), cast[ID](nativeResetItem)
      )
      check resetCount == 1

      app.mainMenu = nil
      window.close()

  test "menu root view owns a menu bar and replaceable content":
    let
      menu = newMenu("Main")
      content = newView()
      root = newMenuRootView(menu, content)

    check root.mainMenu() == menu
    check root.menuBar().menu() == menu
    check root.contentView() == content
    check sameViews(root.arrangedSubviews(), root.menuBar(), content)

    let replacement = newView()
    root.contentView = replacement
    check content.superview().isNil
    check root.contentView() == replacement
    check sameViews(root.arrangedSubviews(), root.menuBar(), replacement)

    let replacementMenu = newMenu("Replacement")
    root.mainMenu = replacementMenu
    check root.menuBar().menu() == replacementMenu

  test "menu bar lists fit below their anchor and keep shortcut labels readable":
    for windowHeight in [552.0'f32, 180.0'f32]:
      let
        frame = rect(0, 0, 640, windowHeight)
        window = newWindow("Menu bar layout", frame = frame)
        mainMenu = newMenu("Main")
        fileMenu = newMenu("File")
        fileItem = newMenuItem("File")
        issues = newMenuItem("Show GitHub Issues and PRs")
      defer:
        window.close()
      issues.setKeyEquivalent(keyH, {kmControl, kmShift})
      fileMenu.add(issues)
      for index in 1 ..< 20:
        fileMenu.add(newMenuItem("File action " & $index))
      fileItem.submenu = fileMenu
      mainMenu.add(fileItem)
      let root = newMenuRootView(mainMenu, newView(), frame)
      window.setContentView(root)
      root.layoutSubtreeIfNeeded()
      require root.menuBar().subviews().len == 1
      let button = PopupMenuButton(root.menuBar().subviews()[0])
      when defined(windows):
        check button.popupPresentation() == ppInline
      button.popupPresentation = ppInline
      button.openPopup()
      require root.subviews()[^1] of PopupListView
      let
        popup = PopupListView(root.subviews()[^1])
        anchor = button.rectToView(button.bounds(), root)
        scroller = popup.popupListScrollerKnobRect(popup.bounds())
      check popup.frame().minX == anchor.minX
      check popup.frame().minY == anchor.maxY
      check popup.frame().maxY <= root.bounds().maxY
      check popup.itemKeyEquivalentText(0) == "Ctrl+Shift+H"
      if windowHeight > 200.0'f32:
        check popup.visibleItemCount() == fileMenu.len
        check scroller.isEmpty
      else:
        check popup.visibleItemCount() < fileMenu.len
        check not scroller.isEmpty
        var shortcut: Fig
        for node in buildRenders(popup)[PopupDrawLevel].nodes:
          if node.kind == nkText and node.renderedText() == "Ctrl+Shift+H":
            shortcut = node
        require shortcut.kind == nkText
        check shortcut.screenBox.x + shortcut.screenBox.w < scroller.minX
      button.closePopup()

  test "in-window menu bars render their active appearance theme":
    for theme in [
      initAquaTheme(),
      initDarkBSDTheme(),
      initMacOSTheme(),
      initMacOSDarkTheme(),
      initPeachyTheme(),
      initSynthwave83Theme(),
    ]:
      let
        root = newView(frame = rect(0, 0, 240, 80))
        mainMenu = newMenu("Main")
        actionsMenu = newMenu("Actions")
        actionsItem = newMenuItem("Actions")
        menuBar = newMenuBar(mainMenu, rect(0, 0, 240, 28))
        appearance = initAppearance(theme)

      actionsItem.submenu = actionsMenu
      discard mainMenu.add(actionsItem)
      menuBar.appearance = appearance
      menuBar.reload()
      root.addSubview(menuBar)
      root.layoutSubtreeIfNeeded()
      require menuBar.subviews().len == 1
      menuBar.subviews()[0].hovered = true

      let
        renders = buildRenders(root)
        barStyle = appearance.resolveBoxStyle(controlStyle(srMenuBar))
        itemStyle =
          appearance.resolveButtonStyle(controlStyle(srMenuBarItem, {ssHovered}))
        itemBounds = menuBar.subviews()[0].bounds()
      var
        barFillFound = false
        itemFillFound = false
        itemTextFound = false
      for node in renders[DefaultDrawLevel].nodes:
        if node.kind == nkRectangle and node.screenBox.w == 240.0 and
            node.screenBox.h == 28.0 and node.fill == barStyle.box.fill:
          barFillFound = true
        elif node.kind == nkRectangle and node.screenBox == itemBounds and
            node.fill == itemStyle.box.fill:
          itemFillFound = true
        elif node.kind == nkText and node.renderedText() == "Actions":
          require node.textLayout.spanColors.len > 0
          itemTextFound = node.textLayout.spanColors[0] == fill(itemStyle.text.color)

      check barFillFound
      check itemFillFound
      check itemTextFound

  test "popup lists without a tab delegate method keep window key view traversal":
    let
      window = newWindow("Popup list tab", frame = rect(0, 0, 320, 200))
      root = newView(frame = rect(0, 0, 320, 200))
      previous = newView(frame = rect(8, 8, 100, 24))
      following = newView(frame = rect(8, 72, 100, 24))
    defer:
      window.close()
    let delegate = PopupTestHost()
    discard delegate.withProtocol(TestPopupDelegate)
    let popup = newPopupListView(delegate = delegate, frame = rect(8, 40, 100, 24))
    previous.focusable = true
    following.focusable = true
    for view in [previous, View(popup), following]:
      root.addSubview(view)
    window.setContentView(root)

    for backwards in [false, true]:
      require window.makeFirstResponder(popup)
      let
        modifiers: set[KeyModifier] =
          if backwards:
            {kmShift}
          else:
            {}
        expected = if backwards: previous else: following
      check window.dispatchKeyDown(KeyEvent(key: keyTab, modifiers: modifiers))
      let focusAdvanced = window.firstResponder() == expected
      check focusAdvanced
      check expected.isFocusVisible()
    check delegate.closes == 0

  test "a popup can outlive its data source and delegate":
    let popup = newPopupListView()
    block:
      let host = PopupTestHost(titles: @["Open"])
      discard host.withProtocol(TestPopupDataSource)
      discard host.withProtocol(TestPopupDelegate)
      popup.dataSource = host
      popup.delegate = host
      check popup.itemText(0) == "Open"
      popup.finishPopupListTracking(popup.bounds(), initPoint(0, 0))
      check host.closes == 1

    check popup.dataSource().isNil
    check popup.delegate().isNil
    check popup.itemCount() == 0
    check popup.itemIsEnabled(0)
    popup.finishPopupListTracking(popup.bounds(), initPoint(0, 0))

  test "popup list keeps transparent view backing behind rounded chrome":
    let popup = newPopupListView(frame = rect(0, 0, 120, 60))
    check popup.background() == color(0.0, 0.0, 0.0, 0.0)
    check not popup.usesThemedRootBackground()

    let
      list = buildRenders(popup, initAppearance(initTheme()))[PopupDrawLevel]
      rootIdx = list.rootIds[0]
      rootNode = list.nodes[int(rootIdx)]

    check rootNode.fill.kind == flColor
    check rootNode.fill.color == color(0.0, 0.0, 0.0, 0.0).rgba

    var
      inheritedPinstripeFound = false
      clippedPopupChromeFound = false

    for idx, node in list.nodes:
      if node.kind == nkRectangle:
        if node.fill.kind == flColor and
            node.fill.color in
            [color(0.96, 0.96, 0.96, 1.0).rgba, color(0.62, 0.62, 0.62, 0.18).rgba]:
          inheritedPinstripeFound = true
        if idx != int(rootIdx) and node.screenBox.x == 0.0 and node.screenBox.y == 0.0 and
            node.screenBox.w == 120.0 and node.screenBox.h == 60.0 and
            NfClipContent in node.flags:
          clippedPopupChromeFound = true

    check not inheritedPinstripeFound
    check clippedPopupChromeFound

  test "popup titles stay clear of checkmarks and align with unchecked rows":
    for scenario in [
      (titles: @["moe (vim)", "normal"], marked: 1, state: bsOn),
      (titles: @["moe (vim)", "normal"], marked: 1, state: bsMixed),
      (titles: @["-", "^", "^2", "^3"], marked: 0, state: bsOn),
    ]:
      let
        appearance = initAppearance(initTheme())
        host = PopupTestHost(
          titles: scenario.titles,
          markedIndex: scenario.marked,
          markedState: scenario.state,
        )
      discard host.withProtocol(TestPopupDataSource)
      let popup = newPopupListView(dataSource = host)
      popup.frame = rect(0, 0, 160, popup.popupListContentSize(appearance).height)
      var
        mark: Fig
        titles: seq[Fig]
      let markText = if scenario.state == bsOn: "✓" else: "-"
      for node in buildRenders(popup, appearance)[PopupDrawLevel].nodes:
        if node.kind == nkText:
          let text = node.renderedText()
          if text == markText:
            mark = node
          elif text in scenario.titles:
            titles.add node
      require mark.kind == nkText
      require titles.len == scenario.titles.len
      for title in titles:
        check mark.screenBox.x + mark.screenBox.w <= title.screenBox.x
        check title.screenBox.x == titles[0].screenBox.x

  test "small checked menus fit their contents and retain the anchor width":
    let
      window = newWindow("Compact checked menus", frame = rect(0, 0, 400, 240))
      root = newView(frame = rect(0, 0, 400, 240))
    defer:
      window.close()
    window.setContentView(root)
    for titles in [@["-", "^", "^2", "^3"], @["moe (vim)", "normal"]]:
      let
        menu = newMenu("Compact")
        button = newPopupMenuButton(titles[0], menu, rect(8, 8, 100, 24))
      for index, title in titles:
        let item = newMenuItem(title)
        if index == 0:
          item.state = bsOn
        menu.add(item)
      root.addSubview(button)
      button.popupPresentation = ppInline
      button.openPopup()
      require root.subviews()[^1] of PopupListView
      let popup = PopupListView(root.subviews()[^1])
      check popup.frame().size.width >= button.bounds().size.width
      check popup.frame().size.width < 180
      button.closePopup()
      button.removeFromSuperview()

  test "menu measurement uses the host font and separates trailing accessories":
    let
      window = newWindow("Menu accessory columns", frame = rect(0, 0, 1200, 240))
      root = newView(frame = rect(0, 0, 1200, 240))
      menu = newMenu("Choices")
      submenu = newMenu("More")
      item = newMenuItem("A long checked menu title with accessories")
      button = newPopupMenuButton("Choices", menu, rect(8, 8, 80, 24))
    defer:
      window.close()
    var appearance = initAppearance(initTheme())
    appearance.setStyle(initStyleSelector(srComboBoxItem), StyleFontSize, 20.0'f32)
    root.appearance = appearance
    item.state = bsOn
    item.subtitle = "Cmd-Shift-X"
    item.submenu = submenu
    submenu.add(newMenuItem("Child"))
    menu.add(item)
    root.addSubview(button)
    window.setContentView(root)
    button.popupPresentation = ppInline
    button.openPopup()
    require root.subviews()[^1] of PopupListView
    let popup = PopupListView(root.subviews()[^1])
    var title, mark, shortcut, arrow: Fig
    for node in buildRenders(popup, appearance)[PopupDrawLevel].nodes:
      if node.kind == nkText:
        case node.renderedText()
        of "✓":
          mark = node
        of "Cmd-Shift-X":
          shortcut = node
        of ">":
          arrow = node
        else:
          title = node
    require title.kind == nkText
    require mark.kind == nkText
    require shortcut.kind == nkText
    require arrow.kind == nkText
    check title.renderedText() == item.title()
    check popup.frame().size.width > 180
    check mark.screenBox.x + mark.screenBox.w <= title.screenBox.x
    check title.screenBox.x + title.screenBox.w <= shortcut.screenBox.x
    check shortcut.screenBox.x + shortcut.screenBox.w <= arrow.screenBox.x
    require button.dispatchPopupKeyDown(KeyEvent(key: keyArrowRight))
    require not button.activeSubmenuButton().isNil
    var childPopup: PopupListView
    for child in popup.subviews():
      if child of PopupListView:
        childPopup = PopupListView(child)
    require not childPopup.isNil
    check childPopup.frame().size.width < 180
    button.closePopup()

  test "menu item models back identifiers hidden rows submenus and validation":
    let
      action = actionSelector("menuModelSpyAction")
      target = newMenuModelSpy(allow = false)
      menu = newMenu("Models")

    menu.itemModels = [
      initMenuItemModel(
        identifier = "run",
        title = "Run",
        subtitle = "Cmd-R",
        action = action,
        target = DynamicAgent(target),
        keyEquivalent = initKeyStroke("r", {kmCommand}),
        representedObject = DynamicAgent(target),
      ),
      initMenuItemModel(identifier = "hidden", title = "Hidden", hidden = true),
      initMenuItemModel(
        identifier = "off", title = "Off", enabled = false, validates = false
      ),
      initMenuItemModel(identifier = "line", separator = true),
      initMenuItemModel(
        identifier = "more",
        title = "More",
        children = [initMenuItemModel(identifier = "child", title = "Child")],
      ),
    ]

    check menu.itemModels.len == 5
    check menu.len == 4
    check menu[0.Natural].identifier == "run"
    check menu[0.Natural].subtitle == "Cmd-R"
    check menu[0.Natural].hasKeyEquivalent()
    check menu[0.Natural].keyEquivalent().text == "r"
    check menu[0.Natural].representedObject() == DynamicAgent(target)
    check menu.find("hidden") == -1
    check menu{-1}.isNil
    check menu{menu.len}.isNil
    check menu{0}.identifier == "run"
    check menu{"missing"}.isNil
    check menu{"run"}.identifier == "run"
    expect KeyError:
      discard menu["missing"]
    check menu["off"].enabled() == false
    check menu[2.Natural].isSeparatorItem()
    let child = menu["more"].submenu()["child"]
    check child.title == "Child"

    menu.update(target)
    check target.events == @["validate:run"]
    check not menu["run"].enabled()
    check menu["run"].state == bsOn
    check menu["run"].subtitle == "validated"
    check not menu.itemModels[0].enabled
    check menu.itemModels[0].state == bsOn
    check menu.itemModels[0].subtitle == "validated"

    target.allow = true
    target.events.setLen(0)
    menu.update(target)
    check target.events == @["validate:run"]
    check menu["run"].enabled()
    check menu.itemModels[0].enabled
    check menu.delete("hidden")
    check menu.itemModels.len == 4

  test "menu item activation signal reports model identifiers":
    let
      window = newWindow("Menu model activation", frame = rect(0, 0, 240, 140))
      root = newView(frame = rect(0, 0, 240, 140))
      menu = newMenu("Choices")
      button = newPopupMenuButton("Choices", menu, rect(8, 8, 96, 24))
      spy = newMenuModelSpy()

    menu.itemModels = [
      initMenuItemModel(identifier = "one", title = "One", validates = false),
      initMenuItemModel(identifier = "two", title = "Two", validates = false),
    ]
    spy.observeProtocol(menu, MenuEvents)
    button.popupPresentation = ppInline
    root.addSubview(button)
    window.setContentView(root)

    discard window.buildRenders()
    check window.clickAt(button.pointToWindow(button.bounds().center()))
    check button.popupOpen()
    check root.subviews()[1] of PopupListView
    let popupList = PopupListView(root.subviews()[1])
    check window.clickAt(
      popupList.pointToWindow(
        popupList.popupListItemRect(popupList.bounds(), 1).center()
      )
    )
    check spy.events == @["activate:two"]

  test "inline popup flips above a button at the bottom edge":
    let
      window = newWindow("Menu popup placement", frame = rect(0, 0, 240, 140))
      root = newView(frame = rect(0, 0, 240, 140))
      menu = newMenu("Choices")
      button = newPopupMenuButton("Choices", menu, rect(8, 108, 160, 24))

    discard menu.add(newMenuItem("One"))
    discard menu.add(newMenuItem("Two"))
    discard menu.add(newMenuItem("Three"))
    button.popupPresentation = ppInline
    root.addSubview(button)
    window.setContentView(root)

    button.openPopup()

    require root.subviews().len == 2
    require root.subviews()[1] of PopupListView
    let popupList = PopupListView(root.subviews()[1])
    check popupList.frame().maxY <= button.frame().minY
    check popupList.frame().minY >= root.bounds().minY
    button.closePopup()

  test "inline popup rows remain selectable outside a clipped composer":
    let
      window = newWindow("Clipped menu", frame = rect(0, 0, 500, 400))
      root = newView(frame = rect(0, 0, 500, 400))
      transcript = newView(frame = rect(0, 0, 500, 240))
      composer = newView(frame = rect(0, 240, 500, 160))
      menu = newMenu("Models")
      button = newPopupMenuButton("Model", menu, rect(12, 115, 180, 24))
      spy = newMenuModelSpy()
    defer:
      window.close()

    for i in 0 ..< 10:
      discard menu.add(
        newMenuItem(
          initMenuItemModel(identifier = $i, title = "Model " & $i, validates = false)
        )
      )
    spy.observeProtocol(menu, MenuEvents)
    var appearance = initAppearance(initTheme())
    appearance.setStyle(initStyleSelector(srComboBoxItem), StyleRowHeight, 19.0'f32)
    composer.appearance = appearance
    button.popupPresentation = ppInline
    composer.clipsToBounds = true
    composer.addSubview(button)
    root.addSubview(transcript)
    root.addSubview(composer)
    window.setContentView(root)

    proc findPopup(view: View): PopupListView =
      for child in view.subviews():
        if child of PopupListView:
          return PopupListView(child)
        let nested = findPopup(child)
        if not nested.isNil:
          return nested

    for presentation in [ppInline, ppAutomatic, ppWindow]:
      button.closePopup()
      spy.events.setLen(0)
      button.popupPresentation = presentation
      button.openPopup()
      let popup = findPopup(root)
      require not popup.isNil
      check popup.rowHeight() == 19.0'f32
      check popup.effectiveAppearance().resolveLength(
        controlStyle(srComboBoxItem), StyleRowHeight, 0.0'f32
      ) == 19.0'f32
      let point =
        popup.pointToWindow(popup.popupListItemRect(popup.bounds(), 1).center())
      check point.y < composer.rectToWindow(composer.bounds()).minY
      discard window.mouseMovedAt(point)
      check button.highlightedIndex() == 1
      check window.clickAt(point)
      check spy.events == @["activate:1"]

  test "inline submenus flip horizontally and remain inside the window":
    for anchorX in [8.0'f32, 330.0'f32]:
      let
        window = newWindow("Submenu edges", frame = rect(0, 0, 500, 300))
        root = newView(frame = rect(0, 0, 500, 300))
        menu = newMenu("Parent")
        submenu = newMenu("Children")
        parent = newMenuItem("More")
        button = newPopupMenuButton("Parent", menu, rect(anchorX, 230, 160, 24))
        spy = newMenuModelSpy()
      defer:
        window.close()
      for i in 0 ..< 6:
        discard submenu.add(
          newMenuItem(
            initMenuItemModel(identifier = $i, title = "Child " & $i, validates = false)
          )
        )
      spy.observeProtocol(submenu, MenuEvents)
      parent.submenu = submenu
      discard menu.add(parent)
      button.popupPresentation = ppInline
      root.addSubview(button)
      window.setContentView(root)
      button.openPopup()
      require root.subviews()[^1] of PopupListView
      let parentList = PopupListView(root.subviews()[^1])
      discard window.mouseMovedAt(
        parentList.pointToWindow(
          parentList.popupListItemRect(parentList.bounds(), 0).center()
        )
      )
      require not button.activeSubmenuButton().isNil
      require parentList.subviews().len > 0
      require parentList.subviews()[^1] of PopupListView
      let
        childList = PopupListView(parentList.subviews()[^1])
        childRect = childList.rectToView(childList.bounds(), root)
        parentRect = parentList.rectToView(parentList.bounds(), root)
      check childRect.minX >= root.bounds().minX
      check childRect.maxX <= root.bounds().maxX
      check childRect.minY >= root.bounds().minY
      check childRect.maxY <= root.bounds().maxY
      if anchorX < 100:
        check childRect.minX >= parentRect.maxX - 2
      else:
        check childRect.maxX <= parentRect.minX + 2
      check window.clickAt(
        childList.pointToWindow(
          childList.popupListItemRect(childList.bounds(), 1).center()
        )
      )
      check spy.events == @["activate:1"]

  test "submenu placement measures items after the menu opens":
    let
      window = newWindow("Dynamic submenu", frame = rect(0, 0, 500, 300))
      root = newView(frame = rect(0, 0, 500, 300))
      menu = newMenu("Parent")
      submenu = newMenu("Children")
      parent = newMenuItem("More")
      item = newMenuItem("Short")
      delegate = GrowingMenuDelegate(item: item)
      button = newPopupMenuButton("Parent", menu, rect(300, 30, 100, 24))
    defer:
      window.close()
    initResponder(delegate)
    discard delegate.withProtocol(GrowingMenuDelegateHooks)
    submenu.delegate = delegate
    discard submenu.add(item)
    parent.submenu = submenu
    discard menu.add(parent)
    button.popupPresentation = ppInline
    root.addSubview(button)
    window.setContentView(root)
    button.openPopup()
    require root.subviews()[^1] of PopupListView
    let parentList = PopupListView(root.subviews()[^1])
    discard window.mouseMovedAt(
      parentList.pointToWindow(
        parentList.popupListItemRect(parentList.bounds(), 0).center()
      )
    )
    require not button.activeSubmenuButton().isNil
    require parentList.subviews().len > 0
    require parentList.subviews()[^1] of PopupListView
    let
      child = PopupListView(parentList.subviews()[^1])
      childRect = child.rectToView(child.bounds(), root)
      parentRect = parentList.rectToView(parentList.bounds(), root)
    check childRect.minX >= root.bounds().minX
    check childRect.maxX <= parentRect.minX + 2

  test "wheel scrolling a nested submenu redraws the window":
    let
      window = newWindow("Nested submenu scroll", frame = rect(0, 0, 800, 600))
      root = newView(frame = rect(0, 0, 800, 600))
      menu = newMenu("Branches")
      repositoryMenu = newMenu("Repository")
      remoteMenu = newMenu("Remote")
      button = newPopupMenuButton("Branches", menu, rect(8, 8, 160, 24))
      repository = newMenuItem("Repository")
      remote = newMenuItem("Check Out Remote Branch")
    defer:
      window.close()
    for i in 0 ..< 60:
      discard remoteMenu.add(newMenuItem("origin/branch-" & $i))
    remote.submenu = remoteMenu
    discard repositoryMenu.add(newMenuItem("Fetch"))
    discard repositoryMenu.add(remote)
    repository.submenu = repositoryMenu
    discard menu.add(newMenuItem("main"))
    discard menu.add(repository)
    button.popupPresentation = ppInline
    button.controlScrollRows = 2
    root.addSubview(button)
    window.setContentView(root)

    proc childList(parent: View): PopupListView =
      for view in parent.subviews():
        if view of PopupListView:
          return PopupListView(view)

    proc rowPoint(list: PopupListView, index: int): Point =
      list.pointToWindow(list.popupListItemRect(list.bounds(), index).center())

    button.openPopup()
    require button.popupOpen()
    let rootList = root.childList()
    require not rootList.isNil
    discard window.mouseMovedAt(rootList.rowPoint(1))
    let repositoryList = rootList.childList()
    require not repositoryList.isNil
    discard window.mouseMovedAt(repositoryList.rowPoint(1))
    let remoteList = repositoryList.childList()
    require not remoteList.isNil
    require remoteList.visibleItemCount() < 60
    let point = remoteList.rowPoint(remoteList.firstIndex() + 2)
    discard window.mouseMovedAt(point)
    for view in [root, rootList, repositoryList, remoteList]:
      view.needsDisplay = false
    check window.scrollWheelAt(point, deltaY = -3.0'f32)
    check remoteList.firstIndex() == 1
    # The window redraws only when the change reaches its content view.
    check root.needsDisplay
    # Submenus move as many rows under Control as the menu they open from.
    check window.scrollWheelAt(point, deltaY = -3.0'f32, modifiers = {kmControl})
    check remoteList.firstIndex() == 3
    button.closePopup()

  test "window popup preference falls back to an inline menu without a native host":
    let
      window = newWindow("Menu popup fallback", frame = rect(0, 0, 240, 140))
      root = newView(frame = rect(0, 0, 240, 140))
      menu = newMenu("Choices")
      button = newPopupMenuButton("Choices", menu, rect(8, 8, 96, 24))

    discard menu.add(newMenuItem("One"))
    button.popupPresentation = ppWindow
    root.addSubview(button)
    window.setContentView(root)

    button.openPopup()

    check button.popupOpen()
    check not window.supportsNativePopupWindows()
    check root.subviews().len == 2
    check root.subviews()[1] of PopupListView
    button.closePopup()

  test "context menu handler is installed once across menu changes":
    let
      view = newView()
      first = newMenu("First")
      second = newMenu("Second")
      initialDepth = DynamicAgent(view).methodStack(rightMouseDown()).len

    view.menu = first
    check DynamicAgent(view).methodStack(rightMouseDown()).len == initialDepth + 1
    view.menu = second
    check view.menu == second
    view.menu = nil
    check view.menu.isNil
    view.menu = nil
    check view.menu.isNil
    var handled = true
    discard DynamicAgent(view).performLocal(rightMouseDown(), MouseEvent(), handled)
    check not handled
    view.properties = {vpDraggable}
    view.menu = first
    check DynamicAgent(view).methodStack(rightMouseDown()).len == initialDepth + 1
    check view.menu == first

  test "view context menu opens on secondary click and dispatches item action":
    let
      window = newWindow("Context menu", frame = rect(0, 0, 240, 160))
      root = newView(frame = rect(0, 0, 240, 160))
      target = newContextSpyView(rect(20, 20, 80, 40))
      menu = newMenu("Actions")
      action = actionSelector("contextSpyAction")
      item = newMenuItem("Run", action)

    discard menu.add(item)
    target.focusable = true
    target.menu = menu
    root.addSubview(target)
    window.setContentView(root)

    check window.makeFirstResponder(target)
    check target.menu == menu
    check window.rightMouseDownAt(initPoint(30, 30), timestamp = 10.0)
    check menu.isOpen()
    check window.hasActiveTransientSession()
    check root.subviews.len == 3
    check root.subviews[1] of PopupMenuButton
    check root.subviews[2] of PopupListView

    let anchor = PopupMenuButton(root.subviews[1])
    check anchor.popupOpen()
    check anchor.hidden()
    check anchor.frame().origin == initPoint(30, 30)
    check window.firstResponder == anchor

    check window.mouseDownAt(initPoint(40, 42), timestamp = 10.1)
    check window.mouseUpAt(initPoint(40, 42), timestamp = 10.2)
    check target.actionCount == 1
    check not menu.isOpen()
    check not window.hasActiveTransientSession()
    check window.firstResponder == target
    check menu.nextResponder() == target
    check root.subviews.len == 1
    check root.subviews[0] == target

  test "tab and backtab dismiss context popup trees and advance restored focus":
    for submenuOpen in [false, true]:
      for backwards in [false, true]:
        let
          window = newWindow("Context tab", frame = rect(0, 0, 320, 200))
          root = newView(frame = rect(0, 0, 320, 200))
          previous = newView(frame = rect(8, 8, 100, 24))
          target = newView(frame = rect(8, 40, 100, 24))
          following = newView(frame = rect(8, 72, 100, 24))
          menu = newMenu("Context")
          submenu = newMenu("More")
          more = newMenuItem("More")
        defer:
          window.close()
        window.setPopupPresentation(ppInline)
        for view in [previous, target, following]:
          view.focusable = true
          root.addSubview(view)
        window.setContentView(root)
        more.submenu = submenu
        discard submenu.add(newMenuItem("One"))
        discard menu.add(more)
        require window.makeFirstResponder(target)
        let anchor = menu.popUpContextMenu(target, initPoint(5, 5))
        require not anchor.isNil
        require anchor.popupOpen()
        if submenuOpen:
          require window.dispatchKeyDown(KeyEvent(key: keyArrowRight))
          require not anchor.activeSubmenuButton().isNil
          require anchor.activeSubmenuButton().popupOpen()

        let
          modifiers: set[KeyModifier] =
            if backwards:
              {kmShift}
            else:
              {}
          expected = if backwards: previous else: following
        check window.dispatchKeyDown(KeyEvent(key: keyTab, modifiers: modifiers))
        check not anchor.popupOpen()
        check anchor.activeSubmenuButton().isNil
        check anchor.superview().isNil
        check not menu.isOpen()
        check not submenu.isOpen()
        check not window.hasActiveTransientSession()
        let focusAdvanced = window.firstResponder() == expected
        check focusAdvanced
        check expected.isFocusVisible()
        check root.subviews().len == 3

  test "view context menu waits for custom right mouse handling":
    let
      window = newWindow("Context fallback", frame = rect(0, 0, 240, 160))
      root = newView(frame = rect(0, 0, 240, 160))
      target = newContextSpyView(rect(20, 20, 80, 40))
      menu = newMenu("Actions")

    discard menu.add(newMenuItem("Run"))
    target.menu = menu
    root.addSubview(target)
    window.setContentView(root)

    target.handlesRightDown = true
    check window.rightMouseDownAt(initPoint(30, 30), timestamp = 20.0)
    check target.rightDownCount == 1
    check not menu.isOpen()
    check not window.hasActiveTransientSession()
    check root.subviews.len == 1

    target.handlesRightDown = false
    check window.rightMouseDownAt(initPoint(30, 30), timestamp = 21.0)
    check target.rightDownCount == 2
    check menu.isOpen()
    check window.hasActiveTransientSession()
    check window.firstResponder of PopupMenuButton

    check window.dispatchKeyDown(KeyEvent(key: keyEscape, keyCode: keyEscape.ord))
    check not menu.isOpen()
    check not window.hasActiveTransientSession()
    check window.firstResponder.isNil
    check menu.nextResponder() == target
    check root.subviews.len == 1
