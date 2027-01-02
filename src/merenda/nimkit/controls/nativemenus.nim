import std/[sets, unicode]

import ./globalmenu

import ../core/events
import ../core/types
import ../responder/keybindings

type
  AboutPanelLink* = object
    ## A clickable text range in an application's About-panel credits.
    text*: string
    url*: string

  NativeMenuModifier* = enum
    nmmShift
    nmmControl
    nmmOption
    nmmCommand

  NativeMenuItemState* = enum
    nmisOff
    nmisOn
    nmisMixed

  NativeMenuDescription* = ref object
    identity*: pointer
    title*: string
    items*: seq[NativeMenuItemDescription]
    refresh*: proc(): NativeMenuDescription {.closure.}
    didClose*: proc() {.closure.}

  NativeMenuItemDescription* = object
    title*: string
    separator*: bool
    enabled*: bool
    hidden*: bool
    state*: NativeMenuItemState
    tag*: int
    keyEquivalent*: string
    modifiers*: set[NativeMenuModifier]
    submenu*: NativeMenuDescription
    activate*: proc() {.closure.}

  NativeMenuAdapter*[MenuType, ItemType] = object
    identity*: proc(menu: MenuType): pointer {.closure.}
    title*: proc(menu: MenuType): string {.closure.}
    items*: proc(menu: MenuType): seq[ItemType] {.closure.}
    describeItem*: proc(item: ItemType): NativeMenuItemDescription {.closure.}
    submenu*: proc(item: ItemType): MenuType {.closure.}
    canActivate*: proc(item: ItemType): bool {.closure.}
    refresh*: proc(menu: MenuType) {.closure.}
    close*: proc(menu: MenuType) {.closure.}
    activate*: proc(menu: MenuType, item: ItemType) {.closure.}

proc nativeMenuActivation[MenuType, ItemType](
    adapter: NativeMenuAdapter[MenuType, ItemType], menu: MenuType, item: ItemType
): proc() {.closure.} =
  result = proc() =
    adapter.activate(menu, item)

proc nativeMenuDescription[MenuType, ItemType](
    menu: MenuType,
    adapter: NativeMenuAdapter[MenuType, ItemType],
    building: var HashSet[pointer],
): NativeMenuDescription =
  result =
    NativeMenuDescription(identity: adapter.identity(menu), title: adapter.title(menu))
  let modelMenu = menu
  result.refresh = proc(): NativeMenuDescription =
    adapter.refresh(modelMenu)
    var refreshedMenus = initHashSet[pointer]()
    refreshedMenus.incl adapter.identity(modelMenu)
    nativeMenuDescription(modelMenu, adapter, refreshedMenus)
  result.didClose = proc() =
    adapter.close(modelMenu)

  for item in adapter.items(menu):
    if item != default(ItemType):
      var nativeItem = adapter.describeItem(item)
      let submenu = adapter.submenu(item)
      if submenu != default(MenuType):
        let submenuKey = adapter.identity(submenu)
        if submenuKey notin building:
          building.incl submenuKey
          nativeItem.submenu = nativeMenuDescription(submenu, adapter, building)
          building.excl submenuKey
      elif adapter.canActivate(item):
        nativeItem.activate = nativeMenuActivation(adapter, menu, item)
      result.items.add nativeItem

proc toNativeMenuDescription*[MenuType, ItemType](
    menu: MenuType, adapter: NativeMenuAdapter[MenuType, ItemType]
): NativeMenuDescription =
  if menu == default(MenuType):
    return nil
  var building = initHashSet[pointer]()
  building.incl adapter.identity(menu)
  nativeMenuDescription(menu, adapter, building)

proc toNativeKeyEquivalent*(stroke: KeyStroke): string =
  if stroke.text.len > 0:
    return stroke.text
  case stroke.key
  of keyA .. keyZ:
    $(char(ord('a') + ord(stroke.key) - ord(keyA)))
  of key1 .. key9:
    $(char(ord('1') + ord(stroke.key) - ord(key1)))
  of key0:
    "0"
  of keyTilde:
    "`"
  of keyMinus:
    "-"
  of keyEqual:
    "="
  of keyLeftBracket:
    "["
  of keyRightBracket:
    "]"
  of keySpace:
    " "
  of keyEscape:
    "\e"
  of keyEnter:
    "\r"
  of keyTab:
    "\t"
  of keyBackspace:
    "\x7f"
  of keySlash:
    "/"
  of keyDot:
    "."
  of keyComma:
    ","
  of keySemicolon:
    ";"
  of keyQuote:
    "'"
  of keyBackslash:
    "\\"
  of keyArrowUp:
    $Rune(0xF700)
  of keyArrowDown:
    $Rune(0xF701)
  of keyArrowLeft:
    $Rune(0xF702)
  of keyArrowRight:
    $Rune(0xF703)
  of keyF1 .. keyF15:
    $Rune(0xF704 + ord(stroke.key) - ord(keyF1))
  of keyInsert:
    $Rune(0xF727)
  of keyDelete:
    $Rune(0xF728)
  of keyHome:
    $Rune(0xF729)
  of keyEnd:
    $Rune(0xF72B)
  of keyPageUp:
    $Rune(0xF72C)
  of keyPageDown:
    $Rune(0xF72D)
  else:
    ""

proc toNativeModifiers*(modifiers: set[KeyModifier]): set[NativeMenuModifier] =
  if kmShift in modifiers:
    result.incl nmmShift
  if kmControl in modifiers:
    result.incl nmmControl
  if kmOption in modifiers:
    result.incl nmmOption
  if kmCommand in modifiers:
    result.incl nmmCommand

proc toNativeState*(state: ButtonState): NativeMenuItemState =
  case state
  of bsOff: nmisOff
  of bsOn: nmisOn
  of bsMixed: nmisMixed

when defined(macosx) and not defined(ios):
  import std/tables

  import darwin/app_kit/[nsapplication, nsevent, nsimage, nsmenu]
  import
    darwin/foundation/
      [nsattributedstring, nsautoreleasepool, nsdictionary, nsrange, nsstring]
  import darwin/objc/runtime

  {.passL: "-framework AppKit".}

  proc setDelegate(menu: NSMenu, delegate: ID) {.objc: "setDelegate:".}
  proc setAutoenablesItems(menu: NSMenu, enabled: BOOL) {.objc: "setAutoenablesItems:".}
  proc setTitle(menu: NSMenu, title: NSString) {.objc: "setTitle:".}
  proc submenu(item: NSMenuItem): NSMenu {.objc: "submenu".}
  proc setState(item: NSMenuItem, state: NSInteger) {.objc: "setState:".}
  proc setHidden(item: NSMenuItem, hidden: BOOL) {.objc: "setHidden:".}
  proc setTag(item: NSMenuItem, tag: NSInteger) {.objc: "setTag:".}
  proc orderFrontStandardAboutPanel(
    application: NSApplication, sender: ID
  ) {.objc: "orderFrontStandardAboutPanel:".}

  proc orderFrontStandardAboutPanelWithOptions(
    application: NSApplication, options: NSDictionary[NSString, NSObject]
  ) {.objc: "orderFrontStandardAboutPanelWithOptions:".}

  proc applicationIconImage(
    application: NSApplication
  ): NSImage {.objc: "applicationIconImage".}

  var
    NSAboutPanelOptionApplicationIcon {.importc.}: NSString
    NSAboutPanelOptionApplicationName {.importc.}: NSString
    NSAboutPanelOptionApplicationVersion {.importc.}: NSString
    NSAboutPanelOptionCredits {.importc.}: NSString
    NSAboutPanelOptionVersion {.importc.}: NSString
    NSLinkAttributeName {.importc.}: NSString

  proc rangeOfString(value, substring: NSString): NSRange {.objc: "rangeOfString:".}

  proc hideOtherApplications(
    application: NSApplication, sender: ID
  ) {.objc: "hideOtherApplications:".}

  proc unhideAllApplications(
    application: NSApplication, sender: ID
  ) {.objc: "unhideAllApplications:".}

  var
    nativeMenuTarget: NSObject
    nativeMenuItemBindings: Table[pointer, proc() {.closure.}]
    nativeMenuBindings: Table[pointer, NativeMenuDescription]
    nativeMenuHandles: Table[pointer, NSMenu]
    nativeMenuTablesReady: bool

  proc rebuildNativeMenuContents(nativeMenu: NSMenu, menu: NativeMenuDescription)

  proc ensureNativeMenuTables() =
    if nativeMenuTablesReady:
      return
    nativeMenuItemBindings = initTable[pointer, proc() {.closure.}]()
    nativeMenuBindings = initTable[pointer, NativeMenuDescription]()
    nativeMenuHandles = initTable[pointer, NSMenu]()
    nativeMenuTablesReady = true

  proc nativeModifierMask(modifiers: set[NativeMenuModifier]): NSEventModifierFlags =
    var mask = 0.uint
    if nmmShift in modifiers:
      mask = mask or uint(NSEventModifierFlagShift)
    if nmmControl in modifiers:
      mask = mask or uint(NSEventModifierFlagControl)
    if nmmOption in modifiers:
      mask = mask or uint(NSEventModifierFlagOption)
    if nmmCommand in modifiers:
      mask = mask or uint(NSEventModifierFlagCommand)
    cast[NSEventModifierFlags](mask)

  proc nativeState(state: NativeMenuItemState): NSInteger =
    case state
    of nmisOff: 0
    of nmisOn: 1
    of nmisMixed: -1

  proc forgetNativeMenu(nativeMenu: NSMenu, forgetMenu: bool) =
    if nativeMenu.isNil:
      return
    for index in 0 ..< nativeMenu.numberOfItems().int:
      let nativeItem = nativeMenu.itemAtIndex(index)
      if not nativeItem.isNil:
        let childMenu = nativeItem.submenu()
        if not childMenu.isNil:
          forgetNativeMenu(childMenu, true)
        nativeMenuItemBindings.del(cast[pointer](nativeItem))
    if forgetMenu:
      let nativeKey = cast[pointer](nativeMenu)
      if nativeKey in nativeMenuBindings:
        let menu = nativeMenuBindings[nativeKey]
        if menu.identity in nativeMenuHandles and
            nativeMenuHandles[menu.identity] == nativeMenu:
          nativeMenuHandles.del(menu.identity)
        nativeMenuBindings.del(nativeKey)

  proc populateNativeMenu(nativeMenu: NSMenu, menu: NativeMenuDescription) =
    for item in menu.items:
      if item.separator:
        nativeMenu.addItem(NSMenuItem.separatorItem())
      else:
        let
          hasSubmenu = not item.submenu.isNil
          action =
            if hasSubmenu or item.activate.isNil:
              cast[SEL](nil)
            else:
              sel_registerName("nimkitMenuItemActivated:")
          nativeItem =
            NSMenuItem.alloc().initWithTitle(item.title, action, item.keyEquivalent)

        nativeItem.setEnabled(item.enabled)
        nativeItem.setHidden(item.hidden)
        nativeItem.setState(nativeState(item.state))
        nativeItem.setTag(item.tag)
        nativeItem.setKeyEquivalentModifierMask(nativeModifierMask(item.modifiers))
        if not action.isNil:
          nativeItem.setTarget(cast[ID](nativeMenuTarget))
          nativeMenuItemBindings[cast[pointer](nativeItem)] = item.activate

        if hasSubmenu:
          let nativeSubmenu = NSMenu.alloc().initWithTitle(item.submenu.title)
          nativeSubmenu.setAutoenablesItems(false)
          nativeSubmenu.setDelegate(cast[ID](nativeMenuTarget))
          nativeMenuBindings[cast[pointer](nativeSubmenu)] = item.submenu
          nativeMenuHandles[item.submenu.identity] = nativeSubmenu
          populateNativeMenu(nativeSubmenu, item.submenu)
          nativeItem.setSubmenu(nativeSubmenu)
          nativeSubmenu.release()

        nativeMenu.addItem(nativeItem)
        nativeItem.release()

  proc rebuildNativeMenuContents(nativeMenu: NSMenu, menu: NativeMenuDescription) =
    let pool = NSAutoreleasePool.alloc().init()
    defer:
      pool.drain()
    ensureNativeMenuTables()
    forgetNativeMenu(nativeMenu, false)
    nativeMenu.removeAllItems()
    nativeMenu.setTitle(menu.title)
    nativeMenuBindings[cast[pointer](nativeMenu)] = menu
    nativeMenuHandles[menu.identity] = nativeMenu
    populateNativeMenu(nativeMenu, menu)

  proc nativeMenuItemActivated(
      self: ID, command: SEL, sender: ID
  ) {.cdecl, raises: [].} =
    discard self
    discard command
    try:
      ensureNativeMenuTables()
      let senderKey = cast[pointer](sender)
      if senderKey in nativeMenuItemBindings:
        nativeMenuItemBindings[senderKey]()
    except Exception as error:
      echo "NimKit native menu action failed: ", error.msg

  proc nativeMenuWillOpen(self: ID, command: SEL, sender: ID) {.cdecl, raises: [].} =
    discard self
    discard command
    try:
      ensureNativeMenuTables()
      let senderKey = cast[pointer](sender)
      if senderKey in nativeMenuBindings:
        let menu = nativeMenuBindings[senderKey]
        if not menu.refresh.isNil:
          let refreshed = menu.refresh()
          if not refreshed.isNil:
            rebuildNativeMenuContents(cast[NSMenu](sender), refreshed)
    except Exception as error:
      echo "NimKit native menu update failed: ", error.msg

  proc nativeMenuDidClose(self: ID, command: SEL, sender: ID) {.cdecl, raises: [].} =
    discard self
    discard command
    try:
      ensureNativeMenuTables()
      let senderKey = cast[pointer](sender)
      if senderKey in nativeMenuBindings:
        let menu = nativeMenuBindings[senderKey]
        if not menu.didClose.isNil:
          menu.didClose()
    except Exception as error:
      echo "NimKit native menu close failed: ", error.msg

  proc ensureNativeMenuTarget() =
    if not nativeMenuTarget.isNil:
      return
    const NativeMenuTargetClassName = "NimKitNativeMenuTarget"
    var targetClass = getClass(NativeMenuTargetClassName)
    if targetClass.isNil:
      targetClass =
        allocateClassPair(getClass("NSObject"), NativeMenuTargetClassName, 0)
      discard targetClass.addMethod(
        sel_registerName("nimkitMenuItemActivated:"), nativeMenuItemActivated
      )
      discard
        targetClass.addMethod(sel_registerName("menuWillOpen:"), nativeMenuWillOpen)
      discard
        targetClass.addMethod(sel_registerName("menuDidClose:"), nativeMenuDidClose)
      targetClass.registerClassPair()
    nativeMenuTarget = cast[NSObject](targetClass.new())

  proc showStandardAboutPanel*(
      applicationName = "",
      applicationVersion = "",
      buildVersion = "",
      credits = "",
      creditLinks: openArray[AboutPanelLink] = [],
  ) =
    let application = NSApplication.sharedApplication()
    if applicationName.len == 0 and applicationVersion.len == 0 and buildVersion.len == 0 and
        credits.len == 0:
      application.orderFrontStandardAboutPanel(cast[ID](nil))
      return
    let options = newMutableDictionary[NSString, NSObject]()
    defer:
      options.release()
    if applicationName.len > 0:
      options[NSAboutPanelOptionApplicationName] =
        cast[NSObject](toNSString(applicationName))
    let icon = application.applicationIconImage()
    if not icon.isNil:
      options[NSAboutPanelOptionApplicationIcon] = cast[NSObject](icon)
    if applicationVersion.len > 0:
      options[NSAboutPanelOptionApplicationVersion] =
        cast[NSObject](toNSString(applicationVersion))
    if buildVersion.len > 0:
      options[NSAboutPanelOptionVersion] = cast[NSObject](toNSString(buildVersion))
    if credits.len > 0:
      let creditsText = toNSString(credits)
      let attributedCredits =
        NSMutableAttributedString.alloc().initWithString(creditsText)
      defer:
        attributedCredits.release()
      for link in creditLinks:
        if link.text.len > 0 and link.url.len > 0:
          let range = creditsText.rangeOfString(toNSString(link.text))
          if range.location != cast[NSUInteger](NSNotFound):
            attributedCredits.addAttributeValueRange(
              NSLinkAttributeName, cast[NSObject](toNSString(link.url)), range
            )
      options[NSAboutPanelOptionCredits] = cast[NSObject](attributedCredits)
    application.orderFrontStandardAboutPanelWithOptions(options)

  proc hideOtherNativeApplications*() =
    NSApplication.sharedApplication().hideOtherApplications(cast[ID](nil))

  proc unhideAllNativeApplications*() =
    NSApplication.sharedApplication().unhideAllApplications(cast[ID](nil))

  proc installNativeMenus*(
      menu: NativeMenuDescription, windowsMenu: pointer, servicesMenu: pointer
  ) =
    # Model changes can arrive between native event polls, outside Siwin's pool.
    # Drain AppKit's temporary menu trees before returning to the caller.
    let pool = NSAutoreleasePool.alloc().init()
    defer:
      pool.drain()
    ensureNativeMenuTables()
    ensureNativeMenuTarget()
    let application = NSApplication.sharedApplication()
    if menu.isNil:
      application.setMainMenu(nil)
      application.setWindowsMenu(nil)
      application.setServicesMenu(nil)
      nativeMenuItemBindings.clear()
      nativeMenuBindings.clear()
      nativeMenuHandles.clear()
      return

    let oldMainMenu = application.mainMenu()
    if not oldMainMenu.isNil:
      forgetNativeMenu(oldMainMenu, true)
    nativeMenuItemBindings.clear()
    nativeMenuBindings.clear()
    nativeMenuHandles.clear()

    let nativeRoot = NSMenu.alloc().initWithTitle(menu.title)
    try:
      nativeRoot.setAutoenablesItems(false)
      nativeMenuBindings[cast[pointer](nativeRoot)] = menu
      nativeMenuHandles[menu.identity] = nativeRoot
      populateNativeMenu(nativeRoot, menu)
      application.setMainMenu(nativeRoot)

      if not windowsMenu.isNil and windowsMenu in nativeMenuHandles:
        application.setWindowsMenu(nativeMenuHandles[windowsMenu])
      else:
        application.setWindowsMenu(nil)
      if not servicesMenu.isNil and servicesMenu in nativeMenuHandles:
        application.setServicesMenu(nativeMenuHandles[servicesMenu])
      else:
        application.setServicesMenu(nil)
    finally:
      nativeRoot.release()

  proc installNativeMenuWaker*(wake: GlobalMenuWake) =
    discard

  proc nativeMenusShown*(): bool =
    ## The macOS menu bar always shows the installed main menu.
    true

  proc pollNativeMenus*(): tuple[shownChanged, handled: bool] =
    discard

elif (defined(linux) or defined(bsd)) and not defined(android):
  # The desktop's global menu: the description is flattened into dbusmenu
  # nodes for the menu thread, and the callbacks stay here, on the
  # application thread, by node id.
  var
    exportedActions: seq[proc() {.closure.}]
    exportedMenus: seq[NativeMenuDescription]
    exportedRevision: uint32
    globalMenuWake: GlobalMenuWake

  proc dbusMenuShortcut(item: NativeMenuItemDescription): seq[string] =
    let key = dbusMenuKeyName(item.keyEquivalent)
    if key.len > 0:
      if nmmControl in item.modifiers:
        result.add "Control"
      if nmmShift in item.modifiers or
          (item.keyEquivalent.len == 1 and item.keyEquivalent[0] in {'A' .. 'Z'}):
        result.add "Shift"
      if nmmOption in item.modifiers:
        result.add "Alt"
      if nmmCommand in item.modifiers:
        result.add "Super"
      result.add key

  proc addGlobalMenuNodes(
      nodes: var seq[GlobalMenuNode],
      actions: var seq[proc() {.closure.}],
      menus: var seq[NativeMenuDescription],
      parent: int32,
      menu: NativeMenuDescription,
  ) =
    for item in menu.items:
      let id = int32(nodes.len)
      var node = GlobalMenuNode(
        separator: item.separator,
        enabled: item.enabled,
        visible: not item.hidden,
        toggleState: -1,
        submenu: not item.submenu.isNil,
      )
      if not item.separator:
        node.label = dbusMenuLabel(item.title)
        node.shortcut = dbusMenuShortcut(item)
        node.enabled = item.enabled and (node.submenu or not item.activate.isNil)
        case item.state
        of nmisOff:
          discard
        of nmisOn:
          node.toggleState = 1
        of nmisMixed:
          node.toggleState = 2
      nodes.add node
      actions.add item.activate
      menus.add item.submenu
      nodes[parent].kids.add id
      if not item.submenu.isNil:
        addGlobalMenuNodes(nodes, actions, menus, id, item.submenu)

  proc globalMenuNodes*(
      menu: NativeMenuDescription
  ): tuple[
    nodes: seq[GlobalMenuNode],
    actions: seq[proc() {.closure.}],
    menus: seq[NativeMenuDescription],
  ] =
    ## The main menu as dbusmenu nodes, with each node's activation and
    ## submenu by id. The root is node 0; a nil menu gives the root alone.
    result.nodes.add globalMenuRoot()
    result.actions.add nil
    result.menus.add menu
    if not menu.isNil:
      addGlobalMenuNodes(result.nodes, result.actions, result.menus, 0, menu)

  proc installNativeMenuWaker*(wake: GlobalMenuWake) =
    ## Set how the menu thread wakes the application's event loop.
    globalMenuWake = wake

  proc nativeMenusShown*(): bool =
    ## Whether a global menu shows the installed main menu.
    globalMenuActive()

  proc showStandardAboutPanel*(
      applicationName = "",
      applicationVersion = "",
      buildVersion = "",
      credits = "",
      creditLinks: openArray[AboutPanelLink] = [],
  ) =
    discard applicationName
    discard applicationVersion
    discard buildVersion
    discard credits
    discard creditLinks

  proc hideOtherNativeApplications*() =
    discard

  proc unhideAllNativeApplications*() =
    discard

  proc installNativeMenus*(
      menu: NativeMenuDescription, windowsMenu: pointer, servicesMenu: pointer
  ) =
    ## Serve `menu` to the desktop's global menu, or stop serving it when nil.
    ## The windows and services menus have no special place there.
    discard windowsMenu
    discard servicesMenu
    if menu.isNil or not globalMenuEnabled():
      stopGlobalMenu()
      reset exportedActions
      reset exportedMenus
      return

    var exported = globalMenuNodes(menu)
    if globalMenuRunning():
      updateGlobalMenu(exported.nodes)
    elif not startGlobalMenu(exported.nodes, globalMenuWake):
      # A missing session bus must not keep the menu's action targets alive.
      reset exportedActions
      reset exportedMenus
      return
    exportedActions = move exported.actions
    exportedMenus = move exported.menus
    exportedRevision = globalMenuRevision()

  proc pollNativeMenus*(): tuple[shownChanged, handled: bool] =
    ## Run what the global menu asked for since the last poll: `shownChanged`
    ## when it started or stopped showing the main menu, `handled` when an
    ## item ran or a menu was validated, so the menu should be described again.
    for event in takeGlobalMenuEvents():
      case event.kind
      of gmeShownChanged:
        result.shownChanged = true
      of gmeClicked:
        # An id from an older layout may name another item now.
        if event.revision == exportedRevision and event.id < exportedActions.len:
          let action = exportedActions[event.id]
          if not action.isNil:
            action()
            result.handled = true
      of gmeAboutToShow:
        if event.revision == exportedRevision and event.id < exportedMenus.len:
          let menu = exportedMenus[event.id]
          if not menu.isNil:
            # Validate the items the way an opening menu does, then close it
            # again: the panel owns the open menu.
            if not menu.refresh.isNil:
              discard menu.refresh()
            if not menu.didClose.isNil:
              menu.didClose()
            result.handled = true

else:
  proc showStandardAboutPanel*(
      applicationName = "",
      applicationVersion = "",
      buildVersion = "",
      credits = "",
      creditLinks: openArray[AboutPanelLink] = [],
  ) =
    discard applicationName
    discard applicationVersion
    discard buildVersion
    discard credits
    discard creditLinks
    discard

  proc hideOtherNativeApplications*() =
    discard

  proc unhideAllNativeApplications*() =
    discard

  proc installNativeMenus*(
      menu: NativeMenuDescription, windowsMenu: pointer, servicesMenu: pointer
  ) =
    discard menu
    discard windowsMenu
    discard servicesMenu

  proc installNativeMenuWaker*(wake: GlobalMenuWake) =
    discard

  proc nativeMenusShown*(): bool =
    false

  proc pollNativeMenus*(): tuple[shownChanged, handled: bool] =
    discard
