import sigils/cloneutils
import std/[options, strutils]

from figdraw import FigIdx

import sigils/core
from sigils/hom import findFirst, get
import sigils/selectors

import ../accessibility/accessibilityprotocols
import ./[buttondrawing, controls]
import ../drawing
import ../core/events
import ../responder/keybindings
import ../containers/listbasics
import ../containers/stackviews
import ./nativemenus as nativeMenus
when (defined(linux) or defined(bsd)) and not defined(android):
  import ./globalmenu
import ./popuplists
import ../responder/responders
import ../core/selectors as nimkitSelectors
import ../themes
import ../core/types
import ../app/windows

type
  MenuItemModel* = object
    identifier*: string
    title*: string
    subtitle*: string
    objectValue*: ObjectValue
    state*: ButtonState
    enabled*: bool
    hidden*: bool
    separator*: bool
    image*: ImageResource
    keyEquivalent*: KeyStroke
    hasKeyEquivalent*: bool
    xTarget: ActionTarget
    action*: ActionSelector
    representedObject*: DynamicAgent
    userInfo*: DynamicAgent
    tag*: int
    validates*: bool
    children*: seq[MenuItemModel]

  MenuItem* = ref object of Responder
    xIdentifier: string
    xTitle: string
    xSubtitle: string
    xAction: ActionSelector
    xTarget: ActionTarget
    xState: ButtonState
    xEnabled: bool
    xHidden: bool
    xKeyEquivalent: KeyStroke
    xHasKeyEquivalent: bool
    xSubmenu: Menu
    xOptionSubmenu: Menu
    xSeparator: bool
    xImage: ImageResource
    xTextColor: Option[Color]
    xTag: int
    xObjectValue: ObjectValue
    xRepresentedObject: DynamicAgent
    xUserInfo: DynamicAgent
    xValidates: bool

  Menu* = ref object of Responder
    xTitle: string
    xItems: seq[MenuItem]
    xItemModels: seq[MenuItemModel]
    xUsesItemModels: bool
    xDataSource: DynamicAgent
    xDelegate: DynamicAgent
    xOpen: bool
    xPresentedNatively: bool

  PopupMenuButton* = ref object of Control
    ## Assign a target and action for a split button. The title performs the
    ## primary action and the arrow opens the menu.
    xTitle: string
    xMenu: Menu
    xPopupList: PopupListView
    xPopupHost: PopupHost
    xPopupOpen: bool
    xOptionDown: bool
    xRestoreResponder: Responder
    xActionStartResponder: Responder
    xUsesCustomRestoreResponder: bool
    xRemoveFromSuperviewOnClose: bool
    xHighlightedIndex: int
    xViewport: RowViewport
    xMaxVisibleItems: int
    xItemHeight: float32
    xItemHeightSet: bool ## An explicit height overrides the theme's.
    xPopupPresentation: PopupPresentation
    xParentPopup: PopupMenuButton
    xChildPopup: PopupMenuButton
    xChildPopupOwnerIndex: int

  MenuBar* = ref object of View
    xMenu: Menu
    xButtons: seq[PopupMenuButton]
    xOpenButton: PopupMenuButton

  MenuRootView* = ref object of StackView
    xMenuBar: MenuBar
    xContentView: View

  MenuActionStart* = proc(): Responder {.closure.}

proc openImpl(menu: Menu)
proc closeImpl(menu: Menu)
proc updateImpl(menu: Menu, start: Responder)
proc performKeyEquivalentImpl(menu: Menu, event: KeyEvent, start: Responder): bool
proc openPopupImpl(button: PopupMenuButton)
proc closePopupImpl(button: PopupMenuButton)
proc reloadImpl(menuBar: MenuBar)
proc rebuildMenuItemsFromModels(menu: Menu)
proc syncNativeMainMenu()
proc syncNativeMainMenu(menu: Menu)
proc syncNativeMainMenu(item: MenuItem)
proc reloadData*(menu: Menu)
proc itemModels*(menu: Menu): seq[MenuItemModel]
proc `itemModels=`*(menu: Menu, models: openArray[MenuItemModel])
proc popupList(button: PopupMenuButton): PopupListView
proc closeChildPopup(button: PopupMenuButton)
proc dismissPopupFromHost(
  button: PopupMenuButton, host: PopupHost, reason: DismissReason
)

proc openSubmenuPopup(button: PopupMenuButton, index: int)
proc submenuCascadeFrame(button: PopupMenuButton, index: int, size: Size): Rect
proc selectRelativeMenuBarButton(button: PopupMenuButton, delta: int): bool
proc handlePopupKeyDown(button: PopupMenuButton, event: KeyEvent): bool
proc syncMenuBarPresentation(menuBar: MenuBar)
proc resolvedPopupPresentation(button: PopupMenuButton): PopupPresentation
proc owningMenuBar(button: PopupMenuButton): MenuBar
proc menu*(view: View): Menu
proc `menu=`*(view: View, menu: Menu)
proc popUpContextMenu*(
  menu: Menu, view: View, event: MouseEvent
): PopupMenuButton {.discardable.}

proc installNativeMainMenu*(menu: Menu, actionStart: MenuActionStart = nil)
proc installNativeWindowsMenu*(menu: Menu)
proc installNativeServicesMenu*(menu: Menu)

proc clone*(model: MenuItemModel): MenuItemModel {.gcsafe.} =
  ## Preserve action target identity when cloning value models on the owning thread.
  result = model
  for name, field in result.fieldPairs:
    when name != "xTarget":
      field = clone(field)

protocol MenuProtocol {.selectorScope: protocol.} from Menu:
  method openMenu*(menu: Menu) =
    menu.openImpl()

  method closeMenu*(menu: Menu) =
    menu.closeImpl()

  method updateMenu*(menu: Menu, start: Responder = nil) =
    menu.updateImpl(start)

  method performMenuKeyEquivalent*(
      menu: Menu, event: KeyEvent, start: Responder
  ): bool =
    menu.performKeyEquivalentImpl(event, start)

protocol MenuDataSource {.selectorScope: protocol.}:
  method menuItemCount*(menu: Menu): int {.optional.}
  method menuItemModelAtIndex*(menu: Menu, index: int): MenuItemModel {.optional.}

protocol MenuEvents:
  proc menuItemDidActivate*(
    menu: Menu, sender: DynamicAgent, identifier: string
  ) {.signal.}

protocol PopupMenuButtonProtocol {.selectorScope: protocol.} from PopupMenuButton:
  method openPopupMenu*(button: PopupMenuButton) =
    button.openPopupImpl()

  method closePopupMenu*(button: PopupMenuButton) =
    button.closePopupImpl()

protocol MenuBarProtocol {.selectorScope: protocol.} from MenuBar:
  method reloadMenuBar*(menuBar: MenuBar) =
    menuBar.reloadImpl()

protocol MenuAccessibility of AccessibilityProtocol:
  method accessibilityRole(menu: Menu): AccessibilityRole =
    arMenu

  method accessibilityLabel(menu: Menu): string =
    menu.xTitle

  method accessibilityValue(menu: Menu): string =
    $menu.xItems.len()

  method isAccessibilityElement(menu: Menu): bool =
    true

protocol MenuItemAccessibility of AccessibilityProtocol:
  method accessibilityRole(item: MenuItem): AccessibilityRole =
    arMenuItem

  method accessibilityLabel(item: MenuItem): string =
    item.xTitle

  method accessibilityValue(item: MenuItem): string =
    case item.xState
    of bsOff: ""
    of bsOn: "on"
    of bsMixed: "mixed"

  method accessibilityTraits(item: MenuItem): AccessibilityTraits =
    if not item.xEnabled:
      result.incl atDisabled
    if not item.xSubmenu.isNil:
      result.incl atButton
    if item.xState in {bsOn, bsMixed}:
      result.incl atSelected

  method isAccessibilityElement(item: MenuItem): bool =
    not item.xSeparator

  method accessibilityActionNames(item: MenuItem): seq[string] =
    if item.xEnabled and not item.xSeparator:
      @[AccessibilityActionPress]
    else:
      @[]

protocol PopupMenuButtonAccessibility of AccessibilityProtocol:
  method accessibilityRole(button: PopupMenuButton): AccessibilityRole =
    arPopupButton

  method accessibilityLabel(button: PopupMenuButton): string =
    if button.xAccessibilityLabel.len > 0: button.xAccessibilityLabel else: button.xTitle

  method accessibilityValue(button: PopupMenuButton): string =
    button.xTitle

  method accessibilityTraits(button: PopupMenuButton): AccessibilityTraits =
    result = button.xAccessibilityTraits + {atButton}
    if not button.enabled():
      result.incl atDisabled
    if button.focused():
      result.incl atFocused

  method isAccessibilityElement(button: PopupMenuButton): bool =
    true

  method accessibilityActionNames(button: PopupMenuButton): seq[string] =
    if not button.target().isNil:
      result.add AccessibilityActionPress
    result.add AccessibilityActionShowMenu

  method accessibilityPerformAction(button: PopupMenuButton, action: string): bool =
    if not button.enabled():
      return false
    if action == AccessibilityActionPress and not button.target().isNil:
      return button.sendAction()
    if action == AccessibilityActionShowMenu:
      button.openPopup()
      return true

protocol MenuBarAccessibility of AccessibilityProtocol:
  method accessibilityRole(menuBar: MenuBar): AccessibilityRole =
    arMenu

  method accessibilityValue(menuBar: MenuBar): string =
    if menuBar.xMenu.isNil:
      "0"
    else:
      $menuBar.xMenu.xItems.len()

  method isAccessibilityElement(menuBar: MenuBar): bool =
    true

protocol MenuBarPresentationLifecycle of ViewLifecycleProtocol:
  proc menuBarDidMoveToWindow(menuBar: MenuBar) {.slotFor: viewDidMoveToWindow.} =
    menuBar.syncMenuBarPresentation()

protocol ViewContextMenuEvents of ResponderEventProtocol:
  method rightMouseDown(view: View, event: MouseEvent): bool =
    let next = view.trySendNext(rightMouseDown(), event)
    if next.isSome and next.get():
      return true
    let menu = view.menu()
    not menu.isNil and not menu.popUpContextMenu(view, event).isNil

proc open*(menu: Menu) =
  menu.openMenu()

proc close*(menu: Menu) =
  menu.closeMenu()

proc update*(menu: Menu, start: Responder = nil) =
  menu.updateMenu(start)

proc performKeyEquivalent*(menu: Menu, event: KeyEvent, start: Responder): bool =
  menu.performMenuKeyEquivalent(event, start)

proc openPopup*(button: PopupMenuButton) =
  button.openPopupMenu()

proc closePopup*(button: PopupMenuButton) =
  button.closePopupMenu()

proc reload*(menuBar: MenuBar) =
  menuBar.reloadMenuBar()

proc target*(model: MenuItemModel): DynamicAgent =
  asDynamicAgent(model.xTarget{})

proc `target=`*(model: var MenuItemModel, target: DynamicAgent) =
  model.xTarget{} = target

proc `target=`*(model: var MenuItemModel, target: ClosureTarget) =
  model.xTarget{} = target

proc `target=`*(model: var MenuItemModel, target: ActionAdapter) =
  model.xTarget{} = target

proc `target=`*(model: var MenuItemModel, target: typeof(nil)) =
  model.target = DynamicAgent(target)

proc initMenuItemModel*(
    identifier = "",
    title = "",
    subtitle = "",
    objectValue = emptyObjectValue(),
    state = bsOff,
    enabled = true,
    hidden = false,
    separator = false,
    image: ImageResource = nil,
    action: ActionSelector = ActionSelector(),
    target: auto = DynamicAgent(nil),
    keyEquivalent = KeyStroke(),
    hasKeyEquivalent = false,
    representedObject: DynamicAgent = nil,
    userInfo: DynamicAgent = nil,
    tag = 0,
    validates = true,
    children: openArray[MenuItemModel] = [],
): MenuItemModel =
  let keyIsSet =
    hasKeyEquivalent or keyEquivalent.text.len > 0 or keyEquivalent.key != keyUnknown or
    keyEquivalent.keyCode != 0
  result = MenuItemModel(
    identifier: identifier,
    title: title,
    subtitle: subtitle,
    objectValue: objectValue,
    state: state,
    enabled: enabled,
    hidden: hidden,
    separator: separator,
    image: image,
    keyEquivalent: keyEquivalent,
    hasKeyEquivalent: keyIsSet,
    action: action,
    representedObject: representedObject,
    userInfo: userInfo,
    tag: tag,
    validates: validates,
    children: @children,
  )
  result.target = target

proc menuItemModelTitle(model: MenuItemModel): string =
  if model.title.len > 0:
    model.title
  else:
    model.objectValue.formatObjectValue(initObjectFormatContext(role = ovrMenu))

proc newMenu*(title = ""): Menu =
  result = Menu(xTitle: title)
  initResponder(result)
  discard result.withProto()
  discard result.withProtocol(MenuAccessibility)

proc newMenuItem*(
    title = "",
    action: ActionSelector = ActionSelector(),
    keyEquivalent = "",
    modifiers: set[KeyModifier] = {},
): MenuItem =
  result = MenuItem(xTitle: title, xAction: action, xEnabled: true, xValidates: true)
  result.xObjectValue = toObj(title)
  initResponder(result)
  if keyEquivalent.len > 0:
    result.xKeyEquivalent = initKeyStroke(keyEquivalent, modifiers)
    result.xHasKeyEquivalent = true
  discard result.withProtocol(MenuItemAccessibility)

proc separatorMenuItem*(): MenuItem =
  result = newMenuItem()
  result.xSeparator = true
  result.xEnabled = false

proc newMenuItem*(
    value: ObjectValue,
    action: ActionSelector = ActionSelector(),
    keyEquivalent = "",
    modifiers: set[KeyModifier] = {},
): MenuItem =
  result = newMenuItem(
    value.formatObjectValue(initObjectFormatContext(role = ovrMenu)),
    action,
    keyEquivalent,
    modifiers,
  )
  result.xObjectValue = value

proc newMenuItem*(model: MenuItemModel): MenuItem =
  if model.separator:
    result = separatorMenuItem()
  else:
    result = newMenuItem(model.menuItemModelTitle(), model.action)
  result.xIdentifier = model.identifier
  result.xSubtitle = model.subtitle
  result.xState = model.state
  result.xEnabled = model.enabled and not model.separator
  result.xHidden = model.hidden
  result.xSeparator = model.separator
  result.xImage = model.image
  result.xTarget = model.xTarget
  result.xRepresentedObject = model.representedObject
  result.xUserInfo = model.userInfo
  result.xTag = model.tag
  result.xValidates = model.validates
  if model.objectValue.isNilOrEmpty() and result.xTitle.len > 0:
    result.xObjectValue = toObj(result.xTitle)
  else:
    result.xObjectValue = model.objectValue
  if model.hasKeyEquivalent:
    result.xKeyEquivalent = model.keyEquivalent
    result.xHasKeyEquivalent = true
  if model.children.len > 0:
    let submenu = newMenu(result.xTitle)
    submenu.itemModels = model.children
    result.xSubmenu = submenu
    submenu.setNextResponder(result)

proc identifier*(item: MenuItem): string =
  item.xIdentifier

proc `identifier=`*(item: MenuItem, identifier: string) =
  item.xIdentifier = identifier

proc title*(item: MenuItem): string =
  item.xTitle

proc `title=`*(item: MenuItem, title: string) =
  item.xTitle = title
  item.xObjectValue = toObj(title)
  item.syncNativeMainMenu()

proc subtitle*(item: MenuItem): string =
  item.xSubtitle

proc `subtitle=`*(item: MenuItem, subtitle: string) =
  item.xSubtitle = subtitle

proc objectValue*(item: MenuItem): ObjectValue =
  item.xObjectValue

proc `objectValue=`*(item: MenuItem, value: ObjectValue) =
  item.xObjectValue = value
  item.xTitle = value.formatObjectValue(initObjectFormatContext(role = ovrMenu))
  item.syncNativeMainMenu()

proc action*(item: MenuItem): ActionSelector =
  item.xAction

proc `action=`*(item: MenuItem, action: ActionSelector) =
  item.xAction = action
  item.syncNativeMainMenu()

proc target*(item: MenuItem): DynamicAgent =
  asDynamicAgent(item.xTarget{})

proc `target=`*(item: MenuItem, target: DynamicAgent) =
  item.xTarget{} = target

proc `target=`*(item: MenuItem, target: Responder) =
  item.target = asDynamicAgent(target)

proc `target=`*(item: MenuItem, target: ClosureTarget) =
  ## Closure targets are retained; ordinary responder targets are non-owning.
  item.xTarget{} = target

proc `target=`*(item: MenuItem, target: ActionAdapter) =
  item.xTarget{} = target

proc `target=`*(item: MenuItem, target: typeof(nil)) =
  item.target = DynamicAgent(target)

proc state*(item: MenuItem): ButtonState =
  item.xState

proc `state=`*(item: MenuItem, state: ButtonState) =
  item.xState = state
  item.syncNativeMainMenu()

proc enabled*(item: MenuItem): bool =
  item.xEnabled

proc `enabled=`*(item: MenuItem, enabled: bool) =
  item.xEnabled = enabled
  item.syncNativeMainMenu()

proc hidden*(item: MenuItem): bool =
  item.xHidden

proc `hidden=`*(item: MenuItem, hidden: bool) =
  item.xHidden = hidden
  item.syncNativeMainMenu()

proc validates*(item: MenuItem): bool =
  item.xValidates

proc `validates=`*(item: MenuItem, validates: bool) =
  item.xValidates = validates

proc keyEquivalent*(item: MenuItem): KeyStroke =
  item.xKeyEquivalent

proc hasKeyEquivalent*(item: MenuItem): bool =
  item.xHasKeyEquivalent

proc setKeyEquivalent*(item: MenuItem, text: string, modifiers: set[KeyModifier] = {}) =
  if text.len == 0:
    item.xKeyEquivalent = KeyStroke()
    item.xHasKeyEquivalent = false
  else:
    item.xKeyEquivalent = initKeyStroke(text, modifiers)
    item.xHasKeyEquivalent = true
  item.syncNativeMainMenu()

proc setKeyEquivalent*(item: MenuItem, key: Key, modifiers: set[KeyModifier] = {}) =
  item.xKeyEquivalent = initKeyStroke(key, modifiers)
  item.xHasKeyEquivalent = true
  item.syncNativeMainMenu()

proc modifierMask*(item: MenuItem): set[KeyModifier] =
  item.xKeyEquivalent.modifiers

proc `modifierMask=`*(item: MenuItem, modifiers: set[KeyModifier]) =
  item.xKeyEquivalent.modifiers = modifiers
  item.xHasKeyEquivalent = true
  item.syncNativeMainMenu()

proc submenu*(item: MenuItem): Menu =
  item.xSubmenu

proc `submenu=`*(item: MenuItem, submenu: Menu) =
  item.xSubmenu = submenu
  if not submenu.isNil:
    submenu.setNextResponder(item)
  item.syncNativeMainMenu()

proc optionSubmenu*(item: MenuItem): Menu =
  ## The alternate submenu shown in a popup while Option or Alt is held.
  item.xOptionSubmenu

proc `optionSubmenu=`*(item: MenuItem, submenu: Menu) =
  item.xOptionSubmenu = submenu
  if not submenu.isNil:
    submenu.setNextResponder(item)
  item.syncNativeMainMenu()

proc isSeparatorItem*(item: MenuItem): bool =
  item.xSeparator

proc image*(item: MenuItem): ImageResource =
  item.xImage

proc `image=`*(item: MenuItem, image: ImageResource) =
  item.xImage = image

proc textColor*(item: MenuItem): Option[Color] =
  ## Title color for an enabled, unhighlighted row; `none` uses the theme.
  item.xTextColor

proc `textColor=`*(item: MenuItem, color: Option[Color]) =
  item.xTextColor = color

proc tag*(item: MenuItem): int =
  item.xTag

proc `tag=`*(item: MenuItem, tag: int) =
  item.xTag = tag
  item.syncNativeMainMenu()

proc representedObject*(item: MenuItem): DynamicAgent =
  item.xRepresentedObject

proc `representedObject=`*(item: MenuItem, value: DynamicAgent) =
  item.xRepresentedObject = value

proc userInfo*(item: MenuItem): DynamicAgent =
  item.xUserInfo

proc `userInfo=`*(item: MenuItem, value: DynamicAgent) =
  item.xUserInfo = value

proc menuItemModel*(item: MenuItem): MenuItemModel =
  let objectValue =
    if item.xObjectValue.isNilOrEmpty() and item.xTitle.len > 0:
      toObj(item.xTitle)
    else:
      item.xObjectValue
  var children: seq[MenuItemModel]
  if not item.xSubmenu.isNil:
    children = item.xSubmenu.itemModels()
  result = initMenuItemModel(
    identifier = item.xIdentifier,
    title = item.xTitle,
    subtitle = item.xSubtitle,
    objectValue = objectValue,
    state = item.xState,
    enabled = item.xEnabled,
    hidden = item.xHidden,
    separator = item.xSeparator,
    image = item.xImage,
    action = item.xAction,
    keyEquivalent = item.xKeyEquivalent,
    hasKeyEquivalent = item.xHasKeyEquivalent,
    representedObject = item.xRepresentedObject,
    userInfo = item.xUserInfo,
    tag = item.xTag,
    validates = item.xValidates,
    children = children,
  )
  result.xTarget = item.xTarget

proc menu*(view: View): Menu =
  if view.xContextMenu.isNil or not (view.xContextMenu of Menu):
    return nil
  Menu(view.xContextMenu)

proc `menu=`*(view: View, menu: Menu) =
  let responder =
    if menu.isNil:
      nil
    else:
      Responder(menu)
  if view.xContextMenu == responder:
    return
  if not view.xContextMenu.isNil and view.xContextMenu.nextResponder() == Responder(
    view
  ):
    view.xContextMenu.clearNextResponder()
  view.xContextMenu = responder
  if not menu.isNil:
    menu.setNextResponder(view)
    if vipContextMenuHandlerInstalled notin view.xPrivProps:
      discard view.pushMethods(ViewContextMenuEvents.init())
      view.xPrivProps.incl vipContextMenuHandlerInstalled

proc title*(menu: Menu): string =
  menu.xTitle

proc `title=`*(menu: Menu, title: string) =
  menu.xTitle = title
  menu.syncNativeMainMenu()

proc presentedNatively*(menu: Menu): bool =
  not menu.isNil and menu.xPresentedNatively

proc `presentedNatively=`*(menu: Menu, presentedNatively: bool) =
  if not menu.isNil:
    menu.xPresentedNatively = presentedNatively

proc delegate*(menu: Menu): DynamicAgent =
  menu.xDelegate

proc `delegate=`*(menu: Menu, delegate: DynamicAgent) =
  menu.xDelegate = delegate

proc `delegate=`*(menu: Menu, delegate: Responder) =
  menu.delegate = DynamicAgent(delegate)

proc dataSource*(menu: Menu): DynamicAgent =
  menu.xDataSource

proc `dataSource=`*(menu: Menu, dataSource: DynamicAgent) =
  if menu.xDataSource == dataSource:
    return
  if not dataSource.isNil:
    discard dataSource.adopt(MenuDataSource)
  menu.xDataSource = dataSource
  menu.reloadData()

proc `dataSource=`*(menu: Menu, dataSource: Responder) =
  menu.dataSource = DynamicAgent(dataSource)

proc items*(menu: Menu): lent seq[MenuItem] =
  menu.xItems

proc itemModels*(menu: Menu): seq[MenuItemModel] =
  if menu.xUsesItemModels:
    return menu.xItemModels
  for item in menu.xItems:
    result.add item.menuItemModel()

proc clearMenuItems(menu: Menu) =
  for item in menu.xItems:
    if not item.isNil and item.nextResponder() == Responder(menu):
      item.clearNextResponder()
  menu.xItems.setLen(0)

proc rebuildMenuItemsFromModels(menu: Menu) =
  menu.clearMenuItems()
  for model in menu.xItemModels:
    if not model.hidden:
      let item = newMenuItem(model)
      menu.xItems.add item
      item.setNextResponder(menu)

proc `itemModels=`*(menu: Menu, models: openArray[MenuItemModel]) =
  menu.xItemModels = @models
  menu.xUsesItemModels = true
  menu.rebuildMenuItemsFromModels()
  menu.syncNativeMainMenu()

proc reloadData*(menu: Menu) =
  if menu.xDataSource.isNil:
    if menu.xUsesItemModels:
      menu.rebuildMenuItemsFromModels()
      menu.syncNativeMainMenu()
    return

  let count = menu.xDataSource.trySendLocal(menuItemCount(), menu)
  if count.isNone:
    return
  var models: seq[MenuItemModel]
  for index in 0 ..< count.get():
    let model =
      menu.xDataSource.trySendLocal(menuItemModelAtIndex(), (menu: menu, index: index))
    if model.isSome:
      models.add model.get()
  menu.itemModels = models

proc len*(menu: Menu): int =
  menu.xItems.len

proc `[]`*(menu: Menu, index: Natural): MenuItem =
  menu.xItems[index]

proc `{}`*(menu: Menu, index: int): MenuItem =
  ## Return nil if the displayed index is out of range.
  if index in 0 ..< menu.len():
    menu.xItems[index]
  else:
    nil

proc find*(menu: Menu, identifier: string): int =
  ## Return the displayed index of an item, or -1 if absent.
  if identifier.len == 0:
    return -1
  for index, item in menu.xItems:
    if not item.isNil and item.identifier() == identifier:
      return index
  -1

proc `{}`*(menu: Menu, identifier: string): MenuItem =
  ## Return the displayed item for this identifier, or nil if absent.
  menu{menu.find(identifier)}

proc `[]`*(menu: Menu, identifier: string): MenuItem =
  ## Return the displayed item for this identifier, or raise KeyError if absent.
  result = menu{identifier}
  if result.isNil:
    raise newException(KeyError, "Menu item not found: " & identifier)

proc visibleModelIndex(menu: Menu, visibleIndex: int): int =
  if visibleIndex < 0:
    return -1
  var current = 0
  for index, model in menu.xItemModels:
    if not model.hidden:
      if current == visibleIndex:
        return index
      inc current
  -1

proc indexOfModelIdentifier(menu: Menu, identifier: string): int =
  if identifier.len == 0:
    return -1
  for index, model in menu.xItemModels:
    if model.identifier == identifier:
      return index
  -1

proc add*(menu: Menu, item: MenuItem): MenuItem {.discardable.} =
  if item.isNil:
    return nil
  if menu.xUsesItemModels:
    menu.xItemModels.add item.menuItemModel()
  menu.xItems.add item
  item.setNextResponder(menu)
  menu.syncNativeMainMenu()
  item

proc add*(menu: Menu, model: MenuItemModel): MenuItem {.discardable.} =
  menu.xUsesItemModels = true
  menu.xItemModels.add model
  if model.hidden:
    menu.syncNativeMainMenu()
    return nil
  let item = newMenuItem(model)
  menu.xItems.add item
  item.setNextResponder(menu)
  menu.syncNativeMainMenu()
  item

proc insert*(menu: Menu, model: MenuItemModel, index: int): MenuItem {.discardable.} =
  ## Inserts at a backing model position, including hidden models. `find` returns
  ## displayed item indices, which can differ when models are hidden.
  menu.xUsesItemModels = true
  let modelIndex =
    if menu.xItemModels.len == 0:
      0
    else:
      max(0, min(index, menu.xItemModels.len))
  menu.xItemModels.insert(model, modelIndex)
  menu.rebuildMenuItemsFromModels()
  menu.syncNativeMainMenu()
  if model.identifier.len > 0:
    return menu{model.identifier}
  if model.hidden:
    return nil
  var visibleIndex = 0
  for index in 0 ..< modelIndex:
    if not menu.xItemModels[index].hidden:
      inc visibleIndex
  if visibleIndex >= 0:
    return menu{visibleIndex}

proc add*(
    menu: Menu,
    title: string,
    action: ActionSelector = ActionSelector(),
    keyEquivalent = "",
    modifiers: set[KeyModifier] = {},
): MenuItem {.discardable.} =
  menu.add(newMenuItem(title, action, keyEquivalent, modifiers))

proc addSeparator*(menu: Menu): MenuItem {.discardable.} =
  menu.add(separatorMenuItem())

proc delete*(menu: Menu, item: MenuItem): bool {.discardable.} =
  if item.isNil:
    return false
  let idx = menu.xItems.find(item)
  if idx < 0:
    return false
  if menu.xUsesItemModels:
    let modelIndex =
      if item.identifier().len > 0:
        menu.indexOfModelIdentifier(item.identifier())
      else:
        menu.visibleModelIndex(idx)
    if modelIndex >= 0:
      menu.xItemModels.delete(modelIndex)
  if item.nextResponder() == Responder(menu):
    item.clearNextResponder()
  menu.xItems.delete(idx)
  menu.syncNativeMainMenu()
  true

proc delete*(menu: Menu, identifier: string): bool {.discardable.} =
  if identifier.len == 0:
    return false
  let item = menu{identifier}
  if not item.isNil:
    return menu.delete(item)
  if menu.xUsesItemModels:
    let modelIndex = menu.indexOfModelIdentifier(identifier)
    if modelIndex >= 0:
      menu.xItemModels.delete(modelIndex)
      menu.rebuildMenuItemsFromModels()
      menu.syncNativeMainMenu()
      return true
  false

proc clear*(menu: Menu) =
  menu.xItemModels.setLen(0)
  menu.xUsesItemModels = false
  menu.clearMenuItems()
  menu.syncNativeMainMenu()

proc menuNeedsUpdate*(menu: Menu) =
  if not menu.xDelegate.isNil:
    discard menu.xDelegate.sendLocalIfHandled(menuNeedsUpdate(), DynamicAgent(menu))

proc openImpl(menu: Menu) =
  menu.menuNeedsUpdate()
  if not menu.xDataSource.isNil:
    menu.reloadData()
  menu.xOpen = true
  if not menu.xDelegate.isNil:
    discard menu.xDelegate.sendLocalIfHandled(menuWillOpen(), DynamicAgent(menu))

proc closeImpl(menu: Menu) =
  menu.xOpen = false
  if not menu.xDelegate.isNil:
    discard menu.xDelegate.sendLocalIfHandled(menuDidClose(), DynamicAgent(menu))

proc isOpen*(menu: Menu): bool =
  menu.xOpen

proc validate*(item: MenuItem, target: DynamicAgent): bool =
  if item.xSeparator or item.xHidden:
    return false
  if not item.xValidates:
    return item.xEnabled
  if not item.xSubmenu.isNil:
    return true
  if item.xAction.name.len == 0:
    return item.xEnabled
  if target.isNil:
    return false
  let validated = target.trySendLocal(
    validateUserInterfaceItem(), ValidationArgs(item: item, action: item.xAction)
  )
  if validated.isSome:
    return validated.get()
  target.respondsTo(item.xAction.name)

proc findActionTarget*(start: Responder, selector: ActionSelector): DynamicAgent =
  let target = start.responderChain().findFirst do(candidate: Responder) -> bool:
    candidate.respondsTo(selector.name)
  target.get(nil).asDynamicAgent()

proc validate*(item: MenuItem, start: Responder): bool =
  let explicitTarget = item.target()
  let target =
    if not explicitTarget.isNil:
      explicitTarget
    else:
      findActionTarget(start, item.xAction)
  item.validate(target)

proc syncMenuItemModelFromItem(menu: Menu, item: MenuItem, visibleIndex: int) =
  if item.isNil or not menu.xUsesItemModels:
    return
  let modelIndex =
    if item.identifier().len > 0:
      menu.indexOfModelIdentifier(item.identifier())
    else:
      menu.visibleModelIndex(visibleIndex)
  if modelIndex >= 0:
    menu.xItemModels[modelIndex] = item.menuItemModel()

proc updateImpl(menu: Menu, start: Responder) =
  menu.menuNeedsUpdate()
  if not menu.xDataSource.isNil:
    menu.reloadData()
  for index, item in menu.xItems:
    if not item.isNil:
      if item.xSubmenu.isNil:
        item.xEnabled = item.validate(start)
      else:
        item.xSubmenu.update(start)
      menu.syncMenuItemModelFromItem(item, index)
  menu.syncNativeMainMenu()

proc notifyMenuItemDidActivate(menu: Menu, item: MenuItem, sender: DynamicAgent) =
  if item.isNil:
    return
  emit menu.menuItemDidActivate(
    if sender.isNil:
      DynamicAgent(item)
    else:
      sender,
    item.identifier(),
  )

proc perform*(item: MenuItem, start: Responder, sender: DynamicAgent = nil): bool =
  if item.xSeparator or item.xHidden or not item.xEnabled:
    return false
  let
    explicitTarget = item.target()
    args = ActionArgs(
      sender:
        if sender.isNil:
          DynamicAgent(item)
        else:
          sender
    )
  if not explicitTarget.isNil:
    return
      item.validate(explicitTarget) and
      explicitTarget.sendLocalIfHandled(item.xAction, args)
  for responder in start.responderChain():
    let target = responder.asDynamicAgent()
    if target.respondsTo(item.xAction.name):
      if not item.validate(target):
        return false
      # respondsTo can see past this responder, while the local send cannot.
      if target.sendLocalIfHandled(item.xAction, args):
        return true

proc findKeyEquivalentItem*(menu: Menu, event: KeyEvent): MenuItem =
  for item in menu.xItems:
    if item.isNil or item.xSeparator or item.xHidden:
      discard
    elif item.xHasKeyEquivalent and item.xKeyEquivalent.matches(event):
      return item
    elif not item.xSubmenu.isNil:
      let found = item.xSubmenu.findKeyEquivalentItem(event)
      if not found.isNil:
        return found

proc performKeyEquivalentImpl(menu: Menu, event: KeyEvent, start: Responder): bool =
  let item = menu.findKeyEquivalentItem(event)
  if item.isNil:
    return false
  result = item.perform(start)
  if result:
    menu.notifyMenuItemDidActivate(item, DynamicAgent(item))

when (defined(macosx) and not defined(ios)) or
    ((defined(linux) or defined(bsd)) and not defined(android)):
  var
    nativeMainMenu: Menu
    nativeWindowsMenu: Menu
    nativeServicesMenu: Menu
    nativeActionStart: MenuActionStart
    nativeMainMenuInstalled: bool
    nativeSyncSuspended: bool

  proc currentNativeActionStart(): Responder =
    if not nativeActionStart.isNil:
      result = nativeActionStart()
    if result.isNil:
      result = Responder(nativeMainMenu)

  proc nativeMenuIdentity(menu: Menu): pointer =
    cast[pointer](menu)

  proc nativeMenuTitle(menu: Menu): string =
    menu.xTitle

  proc nativeMenuItems(menu: Menu): seq[MenuItem] =
    menu.xItems

  proc describeNativeMenuItem(item: MenuItem): nativeMenus.NativeMenuItemDescription =
    result = nativeMenus.NativeMenuItemDescription(
      title: item.xTitle,
      separator: item.xSeparator,
      enabled: item.xEnabled,
      hidden: item.xHidden,
      state: nativeMenus.toNativeState(item.xState),
      tag: item.xTag,
      modifiers: nativeMenus.toNativeModifiers(item.xKeyEquivalent.modifiers),
    )
    if item.xHasKeyEquivalent:
      result.keyEquivalent = nativeMenus.toNativeKeyEquivalent(item.xKeyEquivalent)

  proc nativeSubmenu(item: MenuItem): Menu =
    item.xSubmenu

  proc canActivateNativeMenuItem(item: MenuItem): bool =
    item.xAction.name.len > 0

  proc refreshNativeMenu(menu: Menu) =
    nativeSyncSuspended = true
    try:
      menu.open()
      menu.update(currentNativeActionStart())
    finally:
      nativeSyncSuspended = false

  proc closeNativeMenu(menu: Menu) =
    nativeSyncSuspended = true
    try:
      menu.close()
    finally:
      nativeSyncSuspended = false

  proc activateNativeMenuItem(menu: Menu, item: MenuItem) =
    nativeSyncSuspended = true
    try:
      if item.perform(currentNativeActionStart(), DynamicAgent(item)):
        menu.notifyMenuItemDidActivate(item, DynamicAgent(item))
    finally:
      nativeSyncSuspended = false
    syncNativeMainMenu()

  proc nativeMenuAdapter(): nativeMenus.NativeMenuAdapter[Menu, MenuItem] =
    nativeMenus.NativeMenuAdapter[Menu, MenuItem](
      identity: nativeMenuIdentity,
      title: nativeMenuTitle,
      items: nativeMenuItems,
      describeItem: describeNativeMenuItem,
      submenu: nativeSubmenu,
      canActivate: canActivateNativeMenuItem,
      refresh: refreshNativeMenu,
      close: closeNativeMenu,
      activate: activateNativeMenuItem,
    )

  proc syncNativeMainMenu() =
    if nativeSyncSuspended or not nativeMainMenuInstalled:
      return
    let description =
      nativeMenus.toNativeMenuDescription(nativeMainMenu, nativeMenuAdapter())

    nativeSyncSuspended = true
    try:
      nativeMenus.installNativeMenus(
        description, cast[pointer](nativeWindowsMenu), cast[pointer](nativeServicesMenu)
      )
      when (defined(linux) or defined(bsd)) and not defined(android):
        if not globalMenuRunning():
          nativeMainMenuInstalled = false
          nativeMainMenu = nil
          nativeActionStart = nil
    finally:
      nativeSyncSuspended = false

  proc presentsNatively(root, menu: Menu, item: MenuItem, depth = 0): bool =
    ## Walk the same submenu links as the native description. Responder links are
    ## not ownership: in-window menu bars and popups re-parent the menus they show.
    if root.isNil or depth > 64:
      return false
    if root == menu:
      return true
    for child in root.xItems:
      if child.isNil:
        continue
      if child == item:
        return true
      if child.xSubmenu.presentsNatively(menu, item, depth + 1):
        return true
    false

  proc syncNativeMainMenu(menu: Menu) =
    ## Reinstalling the main menu rebuilds every native item, so skip popup,
    ## context, and option menus that it does not present.
    if nativeSyncSuspended or not nativeMainMenuInstalled or
        not nativeMainMenu.presentsNatively(menu, nil):
      return
    syncNativeMainMenu()

  proc syncNativeMainMenu(item: MenuItem) =
    if nativeSyncSuspended or not nativeMainMenuInstalled or
        not nativeMainMenu.presentsNatively(nil, item):
      return
    syncNativeMainMenu()

  proc installNativeMainMenu*(menu: Menu, actionStart: MenuActionStart = nil) =
    nativeMainMenuInstalled = true
    nativeMainMenu = menu
    nativeWindowsMenu = nil
    nativeServicesMenu = nil
    nativeActionStart = actionStart
    syncNativeMainMenu()

  proc installNativeWindowsMenu*(menu: Menu) =
    nativeWindowsMenu = menu
    syncNativeMainMenu()

  proc installNativeServicesMenu*(menu: Menu) =
    nativeServicesMenu = menu
    syncNativeMainMenu()

  proc pollNativeMainMenu*(): bool =
    ## Run what the system's menu asked for since the last frame. True when
    ## it started or stopped showing the main menu.
    let polled = nativeMenus.pollNativeMenus()
    if polled.handled:
      syncNativeMainMenu()
    polled.shownChanged

else:
  proc syncNativeMainMenu() =
    discard

  proc syncNativeMainMenu(menu: Menu) =
    discard menu

  proc syncNativeMainMenu(item: MenuItem) =
    discard item

  proc installNativeMainMenu*(menu: Menu, actionStart: MenuActionStart = nil) =
    discard menu
    discard actionStart.isNil

  proc installNativeWindowsMenu*(menu: Menu) =
    discard menu

  proc installNativeServicesMenu*(menu: Menu) =
    discard menu

  proc pollNativeMainMenu*(): bool =
    discard

func popupMenuDefaultItemHeight*(): float32 =
  24.0'f32

func popupMenuDefaultMaxVisibleItems*(): int =
  12

func menuBarDefaultHeight*(): float32 =
  28.0'f32

func menuBarHorizontalInset(): float32 =
  8.0'f32

func menuBarItemGap(): float32 =
  2.0'f32

proc title*(button: PopupMenuButton): string =
  button.xTitle

proc `title=`*(button: PopupMenuButton, title: string) =
  if button.xTitle == title:
    return
  button.xTitle = title
  button.invalidateIntrinsicContentSize()
  button.needsDisplay = true

proc menu*(button: PopupMenuButton): Menu =
  button.xMenu

proc `menu=`*(button: PopupMenuButton, menu: Menu) =
  if button.xMenu == menu:
    return
  button.xMenu = menu
  if not menu.isNil:
    menu.setNextResponder(button)
  button.xViewport.reset()
  button.xHighlightedIndex = -1
  button.needsDisplay = true

proc popupOpen*(button: PopupMenuButton): bool =
  button.xPopupOpen

proc highlightedIndex*(button: PopupMenuButton): int =
  button.xHighlightedIndex

proc activeSubmenuButton*(button: PopupMenuButton): PopupMenuButton =
  button.xChildPopup

proc dispatchPopupKeyDown*(button: PopupMenuButton, event: KeyEvent): bool =
  button.handlePopupKeyDown(event)

proc maxVisibleItems*(button: PopupMenuButton): int =
  if button.xMaxVisibleItems > 0:
    button.xMaxVisibleItems
  else:
    popupMenuDefaultMaxVisibleItems()

proc `maxVisibleItems=`*(button: PopupMenuButton, value: int) =
  button.xMaxVisibleItems = max(value, 1)
  button.needsDisplay = true

proc itemHeight*(button: PopupMenuButton): float32 =
  button.xItemHeight

proc `itemHeight=`*(button: PopupMenuButton, value: float32) =
  button.xItemHeight = value.normalizedRowHeight()
  button.xItemHeightSet = true
  button.needsDisplay = true

proc popupPresentation*(button: PopupMenuButton): PopupPresentation =
  button.xPopupPresentation

proc `popupPresentation=`*(button: PopupMenuButton, value: PopupPresentation) =
  if button.xPopupPresentation == value:
    return
  button.xPopupPresentation = value
  if button.popupOpen():
    button.closePopup()

proc menuItemCount(button: PopupMenuButton): int =
  if button.xMenu.isNil:
    return 0
  button.xMenu.len

proc rootPopup(button: PopupMenuButton): PopupMenuButton =
  result = button
  while not result.isNil and not result.xParentPopup.isNil:
    result = result.xParentPopup

proc ownerWindow(button: PopupMenuButton): Window =
  if not button.xParentPopup.isNil:
    return button.xParentPopup.ownerWindow()
  let owner = button.window()
  if owner of Window:
    Window(owner)
  else:
    nil

proc visibleItemCount(button: PopupMenuButton): int =
  var limit = button.maxVisibleItems()
  if button.xMaxVisibleItems == 0:
    let
      root = button.rootPopup()
      owner = button.ownerWindow()
    if not owner.isNil and root.resolvedPopupPresentation() == ppInline:
      let content = owner.contentView()
      if not content.isNil:
        let bounds = content.bounds()
        var availableHeight = bounds.size.height
        if button == root:
          let anchor = button.rectToView(button.bounds(), content)
          availableHeight = max(bounds.maxY - anchor.maxY, anchor.minY - bounds.minY)
        limit = int(max(availableHeight - 2.0'f32, 0) / button.popupList().rowHeight())
  visibleRowItemCount(button.menuItemCount(), limit)

proc popupFirstItemIndex(button: PopupMenuButton): int =
  button.xViewport.firstIndex.clampFirstIndex(
    button.menuItemCount(), button.visibleItemCount()
  )

proc cascadeSuperview(button: PopupMenuButton): View =
  if not button.xParentPopup.isNil:
    return View(button.xParentPopup.popupList())
  let owner = button.ownerWindow()
  if not owner.isNil and not owner.contentView().isNil:
    return owner.contentView()
  button.superview()

proc popupAppearance(
    button: PopupMenuButton, presentation: PopupPresentation
): Appearance =
  if presentation == ppWindow:
    return button.ownerWindow().effectiveAppearance()
  let parent =
    if button.xParentPopup.isNil:
      button.superview()
    else:
      button.cascadeSuperview()
  if not parent.isNil:
    return parent.effectiveAppearance()
  button.effectiveAppearance()

proc menuItem(button: PopupMenuButton, index: int): MenuItem =
  if button.xMenu.isNil or index < 0 or index >= button.xMenu.len:
    return nil
  button.xMenu[index]

proc popupSubmenu(button: PopupMenuButton, item: MenuItem): Menu =
  let alternate = item.optionSubmenu()
  if not alternate.isNil and (
    button.xOptionDown or
    (not button.xChildPopup.isNil and button.xChildPopup.menu() == alternate)
  ):
    return alternate
  item.submenu()

proc menuItemKeyEquivalentText(item: MenuItem): string =
  if item.subtitle().len > 0:
    return item.subtitle()
  if item.hasKeyEquivalent():
    let
      stroke = item.keyEquivalent()
      label =
        case stroke.key
        of keySpace:
          "Space"
        of keyEscape:
          "Esc"
        of keyEnter:
          "Enter"
        of keyTab:
          "Tab"
        of keyBackspace:
          "Backspace"
        of keyPageUp:
          "Page Up"
        of keyPageDown:
          "Page Down"
        of keyHome, keyEnd, keyInsert, keyDelete, keyF1 .. keyF15:
          ($stroke.key)[3 .. ^1]
        of keyArrowLeft, keyArrowRight, keyArrowUp, keyArrowDown:
          ($stroke.key)[8 .. ^1]
        else:
          nativeMenus.toNativeKeyEquivalent(stroke).toUpperAscii()
    if label.len > 0:
      if kmControl in stroke.modifiers:
        result.add "Ctrl+"
      if kmOption in stroke.modifiers:
        when defined(macosx):
          result.add "Opt+"
        else:
          result.add "Alt+"
      if kmShift in stroke.modifiers:
        result.add "Shift+"
      if kmCommand in stroke.modifiers:
        when defined(macosx):
          result.add "Cmd+"
        elif defined(windows):
          result.add "Win+"
        else:
          result.add "Super+"
      result.add label

proc menuItemIsSelectable(button: PopupMenuButton, index: int): bool =
  let item = button.menuItem(index)
  not item.isNil and not item.hidden() and not item.isSeparatorItem() and item.enabled()

proc firstSelectableItemIndex(button: PopupMenuButton): int =
  for index in 0 ..< button.menuItemCount():
    if button.menuItemIsSelectable(index):
      return index
  -1

proc lastSelectableItemIndex(button: PopupMenuButton): int =
  let count = button.menuItemCount()
  if count <= 0:
    return -1
  for index in countdown(count - 1, 0):
    if button.menuItemIsSelectable(index):
      return index
  -1

proc nextSelectableItemIndex(button: PopupMenuButton, startIndex, delta: int): int =
  if delta == 0:
    return -1
  let count = button.menuItemCount()
  if count <= 0:
    return -1
  var index =
    if startIndex < 0:
      if delta > 0:
        0
      else:
        count - 1
    else:
      startIndex
  for _ in 0 ..< count:
    if index < 0:
      index = count - 1
    elif index >= count:
      index = 0
    if button.menuItemIsSelectable(index):
      return index
    index += delta
  -1

proc setPopupNeedsDisplay(button: PopupMenuButton) =
  button.needsDisplay = true
  if not button.xPopupList.isNil:
    button.xPopupList.needsDisplay = true

proc updatePopupModifiers(button: PopupMenuButton, modifiers: set[KeyModifier]): bool =
  let optionDown = kmOption in modifiers
  if button.popupOpen() and button.xOptionDown != optionDown:
    button.xOptionDown = optionDown
    button.setPopupNeedsDisplay()
    result = true

proc setHighlightedIndex(button: PopupMenuButton, index: int, openSubmenu = false) =
  var boundedIndex = if index < 0 or index >= button.menuItemCount(): -1 else: index
  if boundedIndex >= 0 and not button.menuItemIsSelectable(boundedIndex):
    boundedIndex = -1
  if button.xHighlightedIndex == boundedIndex:
    if openSubmenu and boundedIndex >= 0:
      button.openSubmenuPopup(boundedIndex)
    return
  button.xHighlightedIndex = boundedIndex
  if boundedIndex >= 0:
    button.xViewport.scrollToVisible(
      boundedIndex, button.menuItemCount(), button.visibleItemCount()
    )
  if openSubmenu and boundedIndex >= 0:
    button.openSubmenuPopup(boundedIndex)
  elif button.xChildPopupOwnerIndex != boundedIndex:
    button.closeChildPopup()
  button.setPopupNeedsDisplay()

proc scrollPopupRows(button: PopupMenuButton, delta: int) =
  if delta == 0:
    return
  let oldFirst = button.popupFirstItemIndex()
  button.xViewport.scrollBy(delta, button.menuItemCount(), button.visibleItemCount())
  if button.popupFirstItemIndex() != oldFirst:
    button.setPopupNeedsDisplay()

proc actionStartResponder(button: PopupMenuButton): Responder =
  let root = button.rootPopup()
  if not root.isNil and not root.xActionStartResponder.isNil:
    return root.xActionStartResponder
  let owner = button.ownerWindow()
  if owner.isNil:
    Responder(button)
  else:
    owner.keyDispatchTarget(fallback = button)

proc activateItem(button: PopupMenuButton, index: int) =
  let item = button.menuItem(index)
  if item.isNil or item.hidden() or item.isSeparatorItem() or not item.enabled():
    return
  if not button.popupSubmenu(item).isNil:
    button.openSubmenuPopup(index)
    return
  let
    start = button.actionStartResponder()
    root = button.rootPopup()
  # Close the popup tree before performing the action so actions that open
  # modal dialogs or windows (e.g. Open…) do not run while the menu is still
  # on screen.
  if root.isNil:
    button.closePopup()
  else:
    root.closePopup()
  discard item.perform(start, DynamicAgent(item))
  if not button.xMenu.isNil:
    button.xMenu.notifyMenuItemDidActivate(item, DynamicAgent(item))

protocol MenuPopupListDataSource of PopupListDataSource:
  method totalCount(button: PopupMenuButton, popupList: PopupListView): int =
    button.menuItemCount()

  method visibleCount(button: PopupMenuButton, popupList: PopupListView): int =
    button.visibleItemCount()

  method topIndex(button: PopupMenuButton, popupList: PopupListView): int =
    button.popupFirstItemIndex()

  method highlightIndex(button: PopupMenuButton, popupList: PopupListView): int =
    button.xHighlightedIndex

  method heightOfRow(button: PopupMenuButton, popupList: PopupListView): float32 =
    if button.xItemHeightSet:
      return button.itemHeight()
    # Menu rows are drawn without the button's id and classes.
    popupList.effectiveAppearance().resolveLength(
      controlStyle(srComboBoxItem), StyleRowHeight, button.itemHeight()
    )

  method rowAtIndex(
      button: PopupMenuButton, popupList: PopupListView, index: int
  ): PopupListItem =
    let item = button.menuItem(index)
    if item.isNil:
      return PopupListItem(disabled: true)
    let
      separator = item.isSeparatorItem()
      hidden = item.hidden()
    PopupListItem(
      text: (if separator: "" else: item.title()),
      keyEquivalentText: item.menuItemKeyEquivalentText(),
      separator: separator,
      hasSubmenu: not hidden and not button.popupSubmenu(item).isNil,
      reservesSubmenuSpace: not hidden and not item.optionSubmenu().isNil,
      disabled: hidden or not item.enabled(),
      textColor: item.textColor(),
    )

  method stateForItem(
      button: PopupMenuButton, popupList: PopupListView, index: int
  ): ButtonState =
    let item = button.menuItem(index)
    if item.isNil:
      bsOff
    else:
      item.state()

  method isInteractive(button: PopupMenuButton, popupList: PopupListView): bool =
    button.enabled()

  method hasFocus(button: PopupMenuButton, popupList: PopupListView): bool =
    button.isFocused()

  method isShowing(button: PopupMenuButton, popupList: PopupListView): bool =
    button.popupOpen()

proc closePopupRoot(button: PopupMenuButton) =
  let root = button.rootPopup()
  if root.isNil:
    button.closePopup()
  else:
    root.closePopup()

proc dismissPopupAndAdvanceKeyView(button: PopupMenuButton, delta: int) =
  ## Close the whole popup tree, then advance key focus relative to the root
  ## button so Tab cycles through the menu bar and, past its end, through the
  ## remaining key views of the window. A menu bar button that gains focus
  ## opens its popup, mirroring arrow navigation between menus.
  let
    root = button.rootPopup()
    owner = root.ownerWindow()
  button.closePopupRoot()
  if owner.isNil:
    return
  # Context-menu anchors are removed on dismissal. Continue from the restored
  # responder instead of looking up a key view relative to the detached anchor.
  var start = View(root)
  if root.ownerWindow() != owner:
    let restored = owner.firstResponder()
    start =
      if restored of View:
        View(restored)
      else:
        nil
  if delta < 0:
    owner.selectKeyViewPrecedingView(start)
  else:
    owner.selectKeyViewFollowingView(start)
  let next = owner.firstResponder()
  if next.isNil or not (next of PopupMenuButton):
    return
  let nextButton = PopupMenuButton(next)
  if nextButton.owningMenuBar().isNil or nextButton.popupOpen():
    return
  nextButton.openPopup()

proc handlePopupKeyDown(button: PopupMenuButton, event: KeyEvent): bool =
  if not button.xChildPopup.isNil and button.xChildPopup.popupOpen():
    return button.xChildPopup.handlePopupKeyDown(event)
  case event.key
  of keyEscape:
    button.closePopupRoot()
  of keyArrowDown:
    let nextIndex = button.nextSelectableItemIndex(button.xHighlightedIndex + 1, 1)
    button.setHighlightedIndex(nextIndex)
  of keyArrowUp:
    let nextIndex = button.nextSelectableItemIndex(button.xHighlightedIndex - 1, -1)
    button.setHighlightedIndex(nextIndex)
  of keyHome:
    button.setHighlightedIndex(button.firstSelectableItemIndex())
  of keyEnd:
    button.setHighlightedIndex(button.lastSelectableItemIndex())
  of keyArrowRight:
    let item = button.menuItem(button.xHighlightedIndex)
    if not item.isNil and not button.popupSubmenu(item).isNil and item.enabled():
      button.openSubmenuPopup(button.xHighlightedIndex)
    else:
      discard button.selectRelativeMenuBarButton(1)
  of keyArrowLeft:
    if not button.xParentPopup.isNil:
      let parent = button.xParentPopup
      button.closePopup()
      parent.setPopupNeedsDisplay()
    else:
      discard button.selectRelativeMenuBarButton(-1)
  of keyEnter:
    button.activateItem(button.xHighlightedIndex)
  of keyTab:
    if kmShift in event.modifiers:
      button.dismissPopupAndAdvanceKeyView(-1)
    else:
      button.dismissPopupAndAdvanceKeyView(1)
  else:
    return false
  true

protocol MenuPopupListDelegate of PopupListDelegate:
  method highlightRow(button: PopupMenuButton, popupList: PopupListView, index: int) =
    button.setHighlightedIndex(index, openSubmenu = true)

  method activateRow(button: PopupMenuButton, popupList: PopupListView, index: int) =
    button.activateItem(index)

  method dismissAfterActivation(
      button: PopupMenuButton, popupList: PopupListView
  ): bool =
    # Leaf actions close the popup themselves. Selecting a submenu opens it.
    false

  method dismissList(button: PopupMenuButton, popupList: PopupListView) =
    button.closePopupRoot()

  method scrollByRows(button: PopupMenuButton, popupList: PopupListView, delta: int) =
    button.scrollPopupRows(delta)

  method handleKeyDown(
      button: PopupMenuButton, popupList: PopupListView, event: KeyEvent
  ) =
    discard button.handlePopupKeyDown(event)

  method handleFlagsChanged(
      button: PopupMenuButton, popupList: PopupListView, event: KeyEvent
  ) =
    discard button.updatePopupModifiers(event.modifiers)

  method moveFocus(button: PopupMenuButton, popupList: PopupListView, delta: int) =
    button.dismissPopupAndAdvanceKeyView(delta)

proc popupList(button: PopupMenuButton): PopupListView =
  if button.xPopupList.isNil:
    discard button.withProtocol(MenuPopupListDataSource)
    discard button.withProtocol(MenuPopupListDelegate)
    button.xPopupList = newPopupListView(dataSource = button, delegate = button)
  button.xPopupList

proc controlScrollRows*(button: PopupMenuButton): int =
  ## The number of menu rows a wheel event moves while Control is held.
  ## Submenus opened from this menu use the same number.
  button.popupList().controlScrollRows()

proc `controlScrollRows=`*(button: PopupMenuButton, rows: Positive) =
  button.popupList().controlScrollRows = rows

proc resolvedPopupPresentation(button: PopupMenuButton): PopupPresentation =
  if not button.xParentPopup.isNil:
    return ppInline
  # Children draw inside the root host. A window sized for the root list
  # alone would clip them. Check after menu delegates have populated the list.
  if button.xPopupPresentation == ppAutomatic:
    for item in button.xMenu.items():
      if not item.hidden() and
          (not item.submenu().isNil or not item.optionSubmenu().isNil):
        return ppInline
  button.ownerWindow().resolvedPopupPresentation(button.xPopupPresentation)

proc popupPlaceAbove(button: PopupMenuButton, height: float32): bool =
  let owner = button.ownerWindow()
  if owner.isNil or owner.contentView().isNil:
    return false
  let
    anchorFrame = button.rectToWindow(button.bounds())
    contentBounds = owner.contentView().bounds()
  anchorFrame.maxY + height > contentBounds.maxY and
    anchorFrame.minY - height >= contentBounds.minY

proc closePopupWindow(button: PopupMenuButton) =
  let host = button.xPopupHost
  button.xPopupHost = nil
  if not host.isNil:
    discard host.dismissPopup()

proc closeChildPopup(button: PopupMenuButton) =
  let child = button.xChildPopup
  button.xChildPopup = nil
  button.xChildPopupOwnerIndex = -1
  if not child.isNil and child.popupOpen():
    child.closePopup()

proc dismissPopupFromHost(
    button: PopupMenuButton, host: PopupHost, reason: DismissReason
) =
  discard reason
  if button.xPopupHost != host:
    return
  button.xPopupHost = nil
  if button.popupOpen():
    button.closePopupImpl()

protocol PopupMenuButtonPopupBehavior of PopupHostBehavior:
  method popupHostDismissed(
      button: PopupMenuButton, host: PopupHost, reason: DismissReason
  ) =
    button.dismissPopupFromHost(host, reason)

  method handlePopupHostKey(button: PopupMenuButton, event: KeyEvent): bool =
    button.handlePopupKeyDown(event)

proc openPopupHost(button: PopupMenuButton): bool =
  let owner = button.ownerWindow()
  if owner.isNil:
    return false
  # The root popup is hosted above clipped ancestors, but retains the appearance
  # of the view that contains its button.
  let
    presentation = button.resolvedPopupPresentation()
    appearance = button.popupAppearance(presentation)
    list = button.popupList()
  list.appearance = appearance
  var size = list.popupListContentSize(appearance)
  size.width = max(size.width, button.bounds.size.width)
  discard button.withProtocol(PopupMenuButtonPopupBehavior)
  let host = newPopupHost(
    owner,
    button,
    list,
    size,
    title = button.title & " Menu",
    presentation = presentation,
    restoreResponder =
      if button.xUsesCustomRestoreResponder:
        button.xRestoreResponder
      else:
        Responder(button),
    inlineParent = button.cascadeSuperview(),
    inlineFrame =
      if button.xParentPopup.isNil:
        AutoRect
      else:
        button.xParentPopup.submenuCascadeFrame(
          button.xParentPopup.xChildPopupOwnerIndex, size
        ),
    placeAbove = button.popupPlaceAbove(size.height),
    behaviorDelegate = button,
    restoreCurrentResponderIfNil = not button.xUsesCustomRestoreResponder,
    managesTransientSession = button.xParentPopup.isNil,
    focusContent = presentation == ppWindow,
  )
  button.xPopupHost = host
  if host.presentPopup():
    return true
  button.xPopupHost = nil
  false

proc owningMenuBar(button: PopupMenuButton): MenuBar =
  let parent = button.superview()
  if parent of MenuBar:
    MenuBar(parent)
  else:
    nil

proc noteMenuBarPopupOpened(button: PopupMenuButton) =
  let menuBar = button.owningMenuBar()
  if not menuBar.isNil:
    menuBar.xOpenButton = button

proc noteMenuBarPopupClosed(button: PopupMenuButton) =
  let menuBar = button.owningMenuBar()
  if not menuBar.isNil and menuBar.xOpenButton == button:
    menuBar.xOpenButton = nil

proc openPopupImpl(button: PopupMenuButton) =
  if button.xMenu.isNil:
    return
  if button.popupOpen():
    return
  button.xMenu.open()
  button.xMenu.update(button.actionStartResponder())
  if button.menuItemCount() == 0:
    button.xMenu.close()
    return
  button.xPopupOpen = true
  button.xHighlightedIndex = button.firstSelectableItemIndex()
  button.xViewport.normalize(button.menuItemCount(), button.visibleItemCount())
  if button.xHighlightedIndex >= 0:
    button.xViewport.scrollToVisible(
      button.xHighlightedIndex, button.menuItemCount(), button.visibleItemCount()
    )
  button.setWidgetState(ssOpen, true)
  if not button.openPopupHost():
    button.xPopupOpen = false
    button.xHighlightedIndex = -1
    button.setWidgetState(ssOpen, false)
    button.xMenu.close()
    return
  button.noteMenuBarPopupOpened()
  button.needsDisplay = true

proc closePopupImpl(button: PopupMenuButton) =
  if not button.popupOpen():
    return
  button.closeChildPopup()
  button.xPopupOpen = false
  button.xOptionDown = false
  button.xHighlightedIndex = -1
  button.closePopupWindow()
  if not button.xMenu.isNil:
    button.xMenu.close()
  if not button.xParentPopup.isNil and button.xParentPopup.xChildPopup == button:
    button.xParentPopup.xChildPopup = nil
    button.xParentPopup.xChildPopupOwnerIndex = -1
  button.noteMenuBarPopupClosed()
  button.setWidgetState(ssOpen, false)
  button.needsDisplay = true
  if button.xRemoveFromSuperviewOnClose and not button.superview().isNil:
    button.removeFromSuperview()

proc drawPopupButtonArrow(
    context: DrawContext, parent: FigIdx, arrowRect: Rect, arrowColor: Color
) =
  if arrowRect.size.width <= 0.0'f32 or arrowRect.size.height <= 0.0'f32:
    return
  let
    width = max(min(arrowRect.size.width * 0.28'f32, 6.0'f32), 4.0'f32)
    centerX = arrowRect.origin.x + arrowRect.size.width * 0.5'f32
    centerY = arrowRect.origin.y + arrowRect.size.height * 0.5'f32
    upY = centerY - 5.0'f32
    downY = centerY + 2.0'f32
  discard context.addRenderRectangle(
    parent, rect(centerX - width * 0.20'f32, upY, width * 0.40'f32, 1.0'f32), arrowColor
  )
  discard context.addRenderRectangle(
    parent,
    rect(centerX - width * 0.35'f32, upY + 1.0'f32, width * 0.70'f32, 1.0'f32),
    arrowColor,
  )
  discard context.addRenderRectangle(
    parent, rect(centerX - width * 0.50'f32, upY + 2.0'f32, width, 1.0'f32), arrowColor
  )
  discard context.addRenderRectangle(
    parent, rect(centerX - width * 0.50'f32, downY, width, 1.0'f32), arrowColor
  )
  discard context.addRenderRectangle(
    parent,
    rect(centerX - width * 0.35'f32, downY + 1.0'f32, width * 0.70'f32, 1.0'f32),
    arrowColor,
  )
  discard context.addRenderRectangle(
    parent,
    rect(centerX - width * 0.20'f32, downY + 2.0'f32, width * 0.40'f32, 1.0'f32),
    arrowColor,
  )

func splitMenuArrowRect(bounds: Rect): Rect =
  let width = min(26.0'f32, bounds.size.width / 2)
  rect(bounds.maxX - width, bounds.minY, width, bounds.size.height)

proc drawSplitMenuButton(button: PopupMenuButton, context: DrawContext) =
  let
    bounds = button.bounds
    states = button.widgetStateSet()
    style = context.appearance.resolveButtonStyle(
      controlStyle(srButton, states, id = button.styleId, classes = button.styleClasses)
    )
    face = bounds.offsetRect(style.faceOffset.width, style.faceOffset.height)
    faceFrame = context.renderRectFor(face)
    arrow = bounds.splitMenuArrowRect()
    body = rect(bounds.minX, bounds.minY, arrow.minX - bounds.minX, bounds.size.height)
  context.drawPushButtonFace(faceFrame, style, states)
  if button.isFocusVisible:
    context.addFocusRing(faceFrame, style.buttonFaceBox(faceFrame))
  context.drawPushButtonCaption(button.title(), style.buttonTextRect(body), style)

  let
    x = arrow.minX + style.faceOffset.width
    y = face.minY + face.size.height / 2
    centerX = x + arrow.size.width / 2
    ink = style.text.color
    separator = fill(color(ink.r, ink.g, ink.b, ink.a * 0.30'f32))
    chevron = fill(ink)
  context.addRenderLine(
    initPoint(x, face.minY + 6), initPoint(x, face.maxY - 6), separator, 1
  )
  context.addRenderLine(
    initPoint(centerX - 3.5, y - 1.5), initPoint(centerX, y + 2), chevron, 1.4
  )
  context.addRenderLine(
    initPoint(centerX, y + 2), initPoint(centerX + 3.5, y - 1.5), chevron, 1.4
  )

protocol PopupMenuButtonDrawing of ViewDrawingProtocol:
  method draw(button: PopupMenuButton, context: DrawContext) =
    if not button.target().isNil:
      button.drawSplitMenuButton(context)
      return
    let states = button.widgetStateSet()
    let isPullDown = button.hasStyleClass("pullDown")
    if not isPullDown:
      let
        style = context.appearance.resolveComboBoxStyle(
          controlStyle(
            srComboBox, states, id = button.styleId, classes = button.styleClasses
          )
        )
        absoluteFrame = context.renderRectFor(button.bounds)
        faceChrome =
          chromeContext(style.chrome, crComboBox, cpFace, style.box.fill, states)
      context.drawChromeBacking(
        faceChrome,
        initChromeExtras(
          context.renderParent(),
          absoluteFrame,
          cornerRadius = style.box.cornerRadius,
          cornerRadii = style.box.cornerRadii,
        ),
      )
      let faceRoot = context.addRenderRectangle(
        absoluteFrame,
        context.appearance.chromeFill(faceChrome),
        style.box.borderColor,
        style.box.borderWidth,
        style.box.cornerRadius,
        style.box.shadows,
        lightMaskContent = true,
        cornerRadii = style.box.cornerRadii,
      )
      context.drawChromeExtras(
        faceChrome,
        initChromeExtras(
          faceRoot,
          absoluteFrame,
          cornerRadius = style.box.cornerRadius,
          cornerRadii = style.box.cornerRadii,
        ),
      )
      if button.isFocusVisible:
        context.addFocusRing(absoluteFrame, style.box)

      let
        arrowRect = style.comboBoxArrowRect(button.bounds)
        arrowFrame = context.renderRectFor(arrowRect)
        arrowChrome =
          chromeContext(style.chrome, crComboBox, cpArrow, style.arrowFill, states)
        separatorRect = rect(
          arrowRect.origin.x,
          arrowRect.origin.y + 2.0'f32,
          1.0'f32,
          max(arrowRect.size.height - 4.0'f32, 0.0'f32),
        )
        separatorChrome = chromeContext(
          style.chrome, crComboBox, cpSeparator, fill(style.box.borderColor), states
        )
        arrowRoot = context.addRenderRectangle(
          faceRoot,
          arrowFrame,
          context.appearance.chromeFill(arrowChrome),
          color(0.0, 0.0, 0.0, 0.0),
          0.0'f32,
        )
      context.drawChromeExtras(
        arrowChrome, initChromeExtras(arrowRoot, arrowFrame, cornerRadius = 0.0'f32)
      )
      discard context.addRenderRectangle(
        faceRoot,
        context.renderRectFor(separatorRect),
        context.appearance.chromeFill(separatorChrome),
      )
      if not context.drawChromeMark(
        chromeContext(style.chrome, crComboBox, cpMark, style.arrowFill, states),
        initChromeExtras(arrowRoot, arrowFrame, markColor = style.arrowColor),
      ):
        context.drawPopupButtonArrow(arrowRoot, arrowFrame, style.arrowColor)
      let textRect = style.comboBoxTextRect(button.bounds)
      context.addText(
        textRect,
        button.title().clippedText(textRect.size.width, style.text),
        style.text,
      )
      return

    let style = context.appearance.resolveButtonStyle(
      controlStyle(
        srMenuBarItem, states, id = button.styleId, classes = button.styleClasses
      )
    )
    let absoluteFrame = context.renderRectFor(button.bounds)
    discard context.addRenderRectangle(
      absoluteFrame, style.box.fill, style.box.borderColor, style.box.borderWidth,
      style.box.cornerRadius, style.box.shadows,
    )
    if button.isFocusVisible and not button.popupOpen():
      context.addFocusRing(absoluteFrame, style.box)
    context.addText(button.bounds.inset(style.text.insets), button.title(), style.text)

protocol PopupMenuButtonEvents of ResponderEventProtocol:
  method mouseEntered(button: PopupMenuButton, event: MouseEvent): bool =
    button.hovered = true
    let menuBar = button.owningMenuBar()
    if not menuBar.isNil and not menuBar.xOpenButton.isNil and
        menuBar.xOpenButton != button and button.enabled():
      menuBar.xOpenButton.closePopup()
      button.openPopup()
    true

  method mouseExited(button: PopupMenuButton, event: MouseEvent): bool =
    button.hovered = false
    button.active = false
    true

  method mouseDown(button: PopupMenuButton, event: MouseEvent): bool =
    if button.enabled() and event.button == mbPrimary:
      button.active = true
      return true

  method mouseUp(button: PopupMenuButton, event: MouseEvent): bool =
    if button.enabled() and event.button == mbPrimary:
      let clicked = button.bounds.contains(event.location)
      button.active = false
      if clicked:
        if button.popupOpen():
          button.closePopup()
        else:
          if not button.target().isNil and
              not button.bounds.splitMenuArrowRect().contains(event.location):
            return button.sendAction()
          button.xOptionDown = kmOption in event.modifiers
          button.openPopup()
      return true

  method flagsChanged(button: PopupMenuButton, event: KeyEvent): bool =
    button.updatePopupModifiers(event.modifiers)

  method keyDown(button: PopupMenuButton, event: KeyEvent): bool =
    if button.popupOpen():
      return button.handlePopupKeyDown(event)
    case event.key
    of keyEscape:
      let root = button.rootPopup()
      if root.isNil:
        button.closePopup()
      else:
        root.closePopup()
      true
    of keyEnter, keyArrowDown:
      if event.key == keyEnter and not button.target().isNil:
        return button.enabled() and button.sendAction()
      button.xOptionDown = kmOption in event.modifiers
      button.openPopup()
      true
    of keyArrowLeft:
      button.selectRelativeMenuBarButton(-1)
    of keyArrowRight:
      button.selectRelativeMenuBarButton(1)
    of keyTab:
      if kmShift in event.modifiers:
        button.dismissPopupAndAdvanceKeyView(-1)
      else:
        button.dismissPopupAndAdvanceKeyView(1)
      true
    else:
      false

protocol PopupMenuButtonStyleLayout of ViewLayoutProtocol:
  method layoutStyleContext(button: PopupMenuButton): StyleContext =
    controlStyle(
      (
        if not button.target().isNil: srButton
        elif button.hasStyleClass("pullDown"): srMenuBarItem
        else: srComboBox
      ),
      button.widgetStateSet(),
      id = button.styleId,
      classes = button.styleClasses,
    )

proc initPopupMenuButtonFields*(
    button: PopupMenuButton, title = "", menu: Menu = nil, frame: Rect = AutoRect
) =
  initControlFields(button, frame, newActionCell())
  button.xTitle = title
  button.xMaxVisibleItems = popupMenuDefaultMaxVisibleItems()
  button.xItemHeight = popupMenuDefaultItemHeight()
  button.xHighlightedIndex = -1
  button.xChildPopupOwnerIndex = -1
  button.xPopupPresentation = ppAutomatic
  button.background = color(0.0, 0.0, 0.0, 0.0)
  button.menu = menu
  button.focusable = true
  discard button.withProto()
  discard button.withProtocol(PopupMenuButtonDrawing)
  discard button.withProtocol(PopupMenuButtonStyleLayout)
  discard button.withProtocol(PopupMenuButtonEvents)
  discard button.withProtocol(PopupMenuButtonAccessibility)
  button.applyInitialFrame(frame)

proc newPopupMenuButton*(
    title = "", menu: Menu = nil, frame: Rect = AutoRect
): PopupMenuButton =
  result = PopupMenuButton()
  initPopupMenuButtonFields(result, title, menu, frame)

proc newPullDownButton*(
    title = "", menu: Menu = nil, frame: Rect = AutoRect
): PopupMenuButton =
  result = newPopupMenuButton(title, menu, frame)
  result.addStyleClass("pullDown")

proc popUpContextMenu*(
    menu: Menu, view: View, event: MouseEvent
): PopupMenuButton {.discardable.} =
  if menu.len == 0 or view.isNil:
    return nil
  let ownerResponder = view.window()
  if not (ownerResponder of Window):
    return nil
  let owner = Window(ownerResponder)
  let content = owner.contentView()
  if content.isNil:
    return nil
  # A secondary click on an inactive window can reach the view before its native
  # focus notification. Make the context-menu owner current before presenting it.
  owner.makeKeyAndOrderFront()

  let
    windowPoint = view.pointToWindow(event.location)
    contentPoint = owner.convertPointToContent(windowPoint)
    anchorFrame = rect(contentPoint.x, contentPoint.y, 0.0'f32, 0.0'f32)

  result = newPopupMenuButton(menu.title(), menu, anchorFrame)
  menu.setNextResponder(view)
  result.hidden = true
  result.xRestoreResponder = owner.firstResponder()
  result.xActionStartResponder = Responder(view)
  result.xUsesCustomRestoreResponder = true
  result.xRemoveFromSuperviewOnClose = true
  content.addSubview(result)
  discard owner.makeFirstResponder(result, focusVisible = false)
  result.openPopup()
  if not result.popupOpen():
    result.removeFromSuperview()
    result = nil

proc popUpContextMenu*(
    menu: Menu, view: View, point: Point
): PopupMenuButton {.discardable.} =
  menu.popUpContextMenu(
    view, MouseEvent(location: point, button: mbSecondary, clickCount: 1)
  )

proc submenuCascadeFrame(button: PopupMenuButton, index: int, size: Size): Rect =
  let
    parentList = button.popupList()
    itemRect = parentList.popupListItemRect(parentList.bounds(), index)
    listWindow = parentList.window()
  var x = max(itemRect.maxX - 1.0'f32, 0.0'f32)
  var y = itemRect.origin.y
  if listWindow of Window:
    let content = Window(listWindow).contentView()
    if not content.isNil and not (content of PopupListView):
      let
        bounds = parentList.rectFromView(content.bounds(), content)
        left = itemRect.minX - size.width + 1.0'f32
      if x + size.width > bounds.maxX and left >= bounds.minX:
        x = left
      x = clamp(x, bounds.minX, max(bounds.minX, bounds.maxX - size.width))
      y = clamp(y, bounds.minY, max(bounds.minY, bounds.maxY - size.height))
  rect(x, y, 0.0'f32, itemRect.size.height)

proc openSubmenuPopup(button: PopupMenuButton, index: int) =
  let item = button.menuItem(index)
  if item.isNil or item.hidden() or not item.enabled():
    button.closeChildPopup()
    return
  let submenu = button.popupSubmenu(item)
  if submenu.isNil:
    button.closeChildPopup()
    return
  if not button.xChildPopup.isNil and button.xChildPopupOwnerIndex == index and
      button.xChildPopup.menu() == submenu and button.xChildPopup.popupOpen():
    return

  button.closeChildPopup()
  let child = newPopupMenuButton(item.title(), submenu)
  child.xParentPopup = button
  child.xPopupPresentation = ppInline
  child.xMaxVisibleItems = button.xMaxVisibleItems
  child.xItemHeight = button.xItemHeight
  child.xItemHeightSet = button.xItemHeightSet
  child.controlScrollRows = button.controlScrollRows
  child.setInheritedAppearance(button.effectiveAppearance())
  button.xChildPopup = child
  button.xChildPopupOwnerIndex = index
  child.openPopup()
  button.setPopupNeedsDisplay()

proc selectRelativeMenuBarButton(button: PopupMenuButton, delta: int): bool =
  ## Focus the next (delta > 0) or previous (delta < 0) enabled menu bar
  ## button, wrapping around the ends. Navigation between menus preserves the
  ## open state: when the current button's popup is open, the target menu
  ## opens too; otherwise only the key focus (highlight) moves.
  let menuBar = button.owningMenuBar()
  if menuBar.isNil or menuBar.xButtons.len == 0 or delta == 0:
    return false
  let currentIndex = menuBar.xButtons.find(button)
  if currentIndex < 0:
    return false

  let openPopup = button.popupOpen()
  var index = currentIndex + delta
  for _ in 0 ..< menuBar.xButtons.len:
    if index < 0:
      index = menuBar.xButtons.len - 1
    elif index >= menuBar.xButtons.len:
      index = 0
    let candidate = menuBar.xButtons[index]
    if not candidate.isNil and candidate.enabled():
      if openPopup and menuBar.xOpenButton != candidate:
        if not menuBar.xOpenButton.isNil:
          menuBar.xOpenButton.closePopup()
        candidate.openPopup()
      let owner = candidate.ownerWindow()
      if not owner.isNil:
        discard owner.makeFirstResponder(candidate, focusVisible = true)
      return true
    index += delta
  false

proc menu*(menuBar: MenuBar): Menu =
  menuBar.xMenu

proc syncMenuBarPresentation(menuBar: MenuBar) =
  menuBar.hidden = menuBar.xMenu.presentedNatively()

proc menuBarItemWidth(menuBar: MenuBar, item: MenuItem): float32 =
  let style =
    menuBar.effectiveAppearance().resolveButtonStyle(controlStyle(srMenuBarItem))
  max(
    textNaturalSize(item.title(), style.text).width + style.text.insets.horizontal,
    style.minSize.width,
  )

proc menuBarNaturalSize(menuBar: MenuBar): Size =
  var width = menuBarHorizontalInset()
  if not menuBar.xMenu.isNil:
    for item in menuBar.xMenu.items:
      if not item.hidden():
        width += menuBar.menuBarItemWidth(item) + menuBarItemGap()
  initSize(width + menuBarHorizontalInset(), menuBarDefaultHeight())

proc clearMenuBarButtons(menuBar: MenuBar) =
  for button in menuBar.xButtons:
    button.closePopup()
    button.removeFromSuperview()
  menuBar.xButtons.setLen(0)
  menuBar.xOpenButton = nil

proc reloadImpl(menuBar: MenuBar) =
  menuBar.clearMenuBarButtons()
  if menuBar.xMenu.isNil:
    menuBar.setNeedsLayout()
    menuBar.needsDisplay = true
    return
  for item in menuBar.xMenu.items:
    if not item.hidden():
      let button = newPullDownButton(item.title(), item.submenu())
      button.enabled = not item.submenu().isNil
      # Let inline menu bar lists use the space beneath their anchor.
      button.xMaxVisibleItems = 0
      when defined(windows):
        # A separate Win32 popup loses the menu bar's client-area positioning.
        button.popupPresentation = ppInline
      menuBar.addSubview(button)
      menuBar.xButtons.add button
  menuBar.setNeedsLayout()
  menuBar.needsDisplay = true

proc `menu=`*(menuBar: MenuBar, menu: Menu) =
  if menuBar.xMenu == menu:
    return
  menuBar.xMenu = menu
  menuBar.syncMenuBarPresentation()
  menuBar.reload()

proc tileMenuBarItems(menuBar: MenuBar) =
  var x = menuBarHorizontalInset()
  let
    bounds = menuBar.bounds()
    buttonHeight = min(max(bounds.size.height - 4.0'f32, 0.0'f32), 24.0'f32)
    buttonY = max((bounds.size.height - buttonHeight) / 2.0'f32, 0.0'f32)
  if menuBar.xMenu.isNil:
    return
  var buttonIndex = 0
  for item in menuBar.xMenu.items:
    if not item.hidden():
      if buttonIndex < menuBar.xButtons.len:
        let button = menuBar.xButtons[buttonIndex]
        let width = menuBar.menuBarItemWidth(item)
        button.title = item.title()
        button.menu = item.submenu()
        button.enabled = not item.submenu().isNil
        button.frame = rect(x, buttonY, width, buttonHeight)
        x += width + menuBarItemGap()
      inc buttonIndex

protocol MenuBarDrawing of ViewDrawingProtocol:
  method drawsStyledBackground(view: View): bool =
    true

  method draw(menuBar: MenuBar, context: DrawContext) =
    let bounds = menuBar.bounds()
    if bounds.isEmpty:
      return
    let style = context.appearance.resolveBoxStyle(
      controlStyle(
        srMenuBar,
        menuBar.widgetStateSet(),
        id = menuBar.styleId,
        classes = menuBar.styleClasses,
      )
    )
    discard context.addRenderRectangle(context.renderRectFor(bounds), style.box.fill)
    if style.box.borderWidth <= 0.0'f32:
      return
    discard context.addRenderRectangle(
      context.renderRectFor(
        rect(
          0.0'f32,
          bounds.maxY - style.box.borderWidth,
          bounds.size.width,
          style.box.borderWidth,
        )
      ),
      fill(style.box.borderColor),
    )

protocol MenuBarLayout of ViewLayoutProtocol:
  method layoutStyleContext(menuBar: MenuBar): StyleContext =
    controlStyle(
      srMenuBar,
      menuBar.widgetStateSet(),
      id = menuBar.styleId,
      classes = menuBar.styleClasses,
    )

  method managesSubviewLayout(menuBar: MenuBar, child: DynamicAgent): bool =
    for button in menuBar.xButtons:
      if child == button:
        return true

  method layoutIntrinsicContentSize(menuBar: MenuBar): IntrinsicSize =
    initIntrinsicSize(menuBar.menuBarNaturalSize())

  method layoutSubviews(menuBar: MenuBar) =
    menuBar.tileMenuBarItems()

proc initMenuBarFields*(menuBar: MenuBar, menu: Menu = nil, frame: Rect = AutoRect) =
  initViewFields(menuBar, frame)
  # Menu items can change independently of the menu bar.
  menuBar{vpCacheIntrinsicSize} = false
  menuBar.background = color(0.0, 0.0, 0.0, 0.0)
  discard menuBar.withProto()
  discard menuBar.withProtocol(MenuBarDrawing)
  discard menuBar.withProtocol(MenuBarLayout)
  discard menuBar.withProtocol(MenuBarAccessibility)
  discard menuBar.withProtocol(MenuBarPresentationLifecycle)
  menuBar.observeProtocol(menuBar, MenuBarPresentationLifecycle)
  menuBar.menu = menu
  menuBar.applyInitialFrame(frame)

proc newMenuBar*(menu: Menu = nil, frame: Rect = AutoRect): MenuBar =
  result = MenuBar()
  initMenuBarFields(result, menu, frame)

proc menuBar*(root: MenuRootView): MenuBar =
  root.xMenuBar

proc mainMenu*(root: MenuRootView): Menu =
  root.xMenuBar.menu()

proc `mainMenu=`*(root: MenuRootView, menu: Menu) =
  root.xMenuBar.menu = menu

proc contentView*(root: MenuRootView): View =
  root.xContentView

proc `contentView=`*(root: MenuRootView, contentView: View) =
  if root.xContentView == contentView:
    return
  if not root.xContentView.isNil:
    root.removeArrangedSubview(root.xContentView)
    root.xContentView.removeFromSuperview()
  root.xContentView = contentView
  if not contentView.isNil:
    root.addArrangedSubview(contentView)

proc initMenuRootViewFields*(
    root: MenuRootView,
    menu: Menu = nil,
    contentView: View = nil,
    frame: Rect = AutoRect,
) =
  initStackViewFields(root, laVertical, frame)
  root.spacing = 0.0'f32
  root.xMenuBar = newMenuBar(menu)
  root.xMenuBar.setHuggingPriority(LayoutPriorityRequired, laVertical)
  root.xMenuBar.setCompressionPriority(LayoutPriorityRequired, laVertical)
  root.addArrangedSubview(root.xMenuBar)
  root.contentView = contentView

proc newMenuRootView*(
    menu: Menu = nil, contentView: View = nil, frame: Rect = AutoRect
): MenuRootView =
  result = MenuRootView()
  initMenuRootViewFields(result, menu, contentView, frame)
