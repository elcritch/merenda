## Serve an application's main menu to the desktop's global menu on Linux and
## the BSDs.
##
## The menu is published as `com.canonical.dbusmenu` at `/MenuBar` and handed
## to `com.canonical.AppMenu.Registrar`, the protocol used by Qt, GTK 3 and
## Electron applications. KDE, Xfce and MATE appmenu panels read it, and so do
## Wayland panels that pair a registration with a window by its process.
##
## libdbus-1 is loaded at run time, so the library adds no build or start-up
## dependency. Without libdbus or a session bus there is no global menu. A
## thread owns the connection and answers the panel immediately, because
## panels open menus with blocking calls. The application thread reads the
## panel's requests with `takeGlobalMenuEvents` after the thread wakes it.
##
## The registrar is never started for the application. Set
## `MERENDA_GLOBAL_MENU=0` to keep the menu in the window.

import std/strutils

when (defined(linux) or defined(bsd)) and not defined(android):
  import std/[atomics, dynlib, locks, os, posix]

type
  GlobalMenuNode* = object
    ## One menu entry as the panel sees it. Its id is its index, and the root
    ## is node 0.
    label*: string ## With underscores doubled, as dbusmenu expects.
    separator*: bool
    enabled*: bool
    visible*: bool
    toggleState*: int ## 0 unchecked, 1 checked, 2 mixed; -1 for no check mark.
    shortcut*: seq[string] ## Modifier names, then the GDK key name.
    submenu*: bool
    kids*: seq[int32]

  GlobalMenuEventKind* = enum
    gmeClicked ## The panel chose item `id`.
    gmeAboutToShow ## The panel is about to open submenu `id`.
    gmeShownChanged ## A registrar took or released the menu.

  GlobalMenuEvent* = object
    kind*: GlobalMenuEventKind
    id*: int32
    revision*: uint32 ## The layout revision the id belongs to.

  GlobalMenuWake* = proc() {.nimcall, gcsafe, raises: [].}
    ## Wakes the application's event loop from the menu thread.

const GlobalMenuEnv* = "MERENDA_GLOBAL_MENU"
  ## Set to `0` to keep the main menu in the window.

func globalMenuRoot*(): GlobalMenuNode =
  GlobalMenuNode(enabled: true, visible: true, toggleState: -1, submenu: true)

func dbusMenuLabel*(title: string): string =
  ## A title as a dbusmenu label: underscores doubled, so none becomes a
  ## mnemonic.
  title.replace("_", "__")

func dbusMenuKeyName*(key: string): string =
  ## A native key equivalent, as `toNativeKeyEquivalent` writes it, as a GDK
  ## key name. Empty when a panel can't show it.
  if key.len == 1:
    let c = key[0]
    result =
      case c
      of 'a' .. 'z', '0' .. '9':
        $c
      of 'A' .. 'Z':
        $c.toLowerAscii
      of '\r':
        "Return"
      of '\t':
        "Tab"
      of '\e':
        "Escape"
      of '\x7f':
        "BackSpace"
      of ' ':
        "space"
      of '-':
        "minus"
      of '=':
        "equal"
      of '+':
        "plus"
      of ',':
        "comma"
      of '.':
        "period"
      of '/':
        "slash"
      of '\\':
        "backslash"
      of ';':
        "semicolon"
      of '\'':
        "apostrophe"
      of '`':
        "grave"
      of '[':
        "bracketleft"
      of ']':
        "bracketright"
      else:
        ""
  elif key.len == 3 and key[0] == '\xEF':
    # AppKit's function-key characters, U+F700 and up, in UTF-8.
    let code =
      ((ord(key[0]) and 0x0F) shl 12) or ((ord(key[1]) and 0x3F) shl 6) or
      (ord(key[2]) and 0x3F)
    result =
      case code
      of 0xF700:
        "Up"
      of 0xF701:
        "Down"
      of 0xF702:
        "Left"
      of 0xF703:
        "Right"
      of 0xF704 .. 0xF712:
        "F" & $(code - 0xF704 + 1)
      of 0xF727:
        "Insert"
      of 0xF728:
        "Delete"
      of 0xF729:
        "Home"
      of 0xF72B:
        "End"
      of 0xF72C:
        "Page_Up"
      of 0xF72D:
        "Page_Down"
      else:
        ""

when (defined(linux) or defined(bsd)) and not defined(android):
  const
    MenuPath = "/MenuBar"
    MenuIface = "com.canonical.dbusmenu"
    RegName = "com.canonical.AppMenu.Registrar"
    RegPath = "/com/canonical/AppMenu/Registrar"
    PropsIface = "org.freedesktop.DBus.Properties"
    IntroIface = "org.freedesktop.DBus.Introspectable"
    MsgCall = 1.cint
    MsgReturn = 2.cint
    MsgError = 3.cint
    MsgSignal = 4.cint

  type
    Iter = object ## DBusMessageIter is opaque and 72 bytes on 64-bit targets.
      data: array[16, uint64]

    DBusErr = object
      name, message: cstring
      bits: cuint
      pad: pointer

    Conn = pointer
    Msg = pointer

  var
    lib: LibHandle
    dbus_error_init: proc(e: ptr DBusErr) {.cdecl, gcsafe.}
    dbus_error_free: proc(e: ptr DBusErr) {.cdecl, gcsafe.}
    dbus_bus_get_private: proc(kind: cint, e: ptr DBusErr): Conn {.cdecl, gcsafe.}
    dbus_bus_get_unique_name: proc(c: Conn): cstring {.cdecl, gcsafe.}
    dbus_bus_add_match: proc(c: Conn, rule: cstring, e: ptr DBusErr) {.cdecl, gcsafe.}
    dbus_connection_set_exit_on_disconnect: proc(c: Conn, b: uint32) {.cdecl, gcsafe.}
    dbus_connection_read_write: proc(c: Conn, timeoutMs: cint): uint32 {.cdecl, gcsafe.}
    dbus_connection_pop_message: proc(c: Conn): Msg {.cdecl, gcsafe.}
    dbus_connection_send:
      proc(c: Conn, m: Msg, serial: ptr uint32): uint32 {.cdecl, gcsafe.}
    dbus_connection_flush: proc(c: Conn) {.cdecl, gcsafe.}
    dbus_connection_close: proc(c: Conn) {.cdecl, gcsafe.}
    dbus_connection_unref: proc(c: Conn) {.cdecl, gcsafe.}
    dbus_message_unref: proc(m: Msg) {.cdecl, gcsafe.}
    dbus_message_get_type: proc(m: Msg): cint {.cdecl, gcsafe.}
    dbus_message_get_path: proc(m: Msg): cstring {.cdecl, gcsafe.}
    dbus_message_get_interface: proc(m: Msg): cstring {.cdecl, gcsafe.}
    dbus_message_get_member: proc(m: Msg): cstring {.cdecl, gcsafe.}
    dbus_message_get_reply_serial: proc(m: Msg): uint32 {.cdecl, gcsafe.}
    dbus_message_new_method_return: proc(m: Msg): Msg {.cdecl, gcsafe.}
    dbus_message_new_error: proc(m: Msg, name, text: cstring): Msg {.cdecl, gcsafe.}
    dbus_message_new_method_call:
      proc(dest, path, iface, meth: cstring): Msg {.cdecl, gcsafe.}
    dbus_message_new_signal: proc(path, iface, name: cstring): Msg {.cdecl, gcsafe.}
    dbus_message_set_auto_start: proc(m: Msg, b: uint32) {.cdecl, gcsafe.}
    dbus_message_iter_init: proc(m: Msg, it: ptr Iter): uint32 {.cdecl, gcsafe.}
    dbus_message_iter_init_append: proc(m: Msg, it: ptr Iter) {.cdecl, gcsafe.}
    dbus_message_iter_get_arg_type: proc(it: ptr Iter): cint {.cdecl, gcsafe.}
    dbus_message_iter_get_basic: proc(it: ptr Iter, v: pointer) {.cdecl, gcsafe.}
    dbus_message_iter_next: proc(it: ptr Iter): uint32 {.cdecl, gcsafe.}
    dbus_message_iter_recurse: proc(it, sub: ptr Iter) {.cdecl, gcsafe.}
    dbus_message_iter_append_basic:
      proc(it: ptr Iter, t: cint, v: pointer): uint32 {.cdecl, gcsafe.}
    dbus_message_iter_open_container:
      proc(it: ptr Iter, t: cint, sig: cstring, sub: ptr Iter): uint32 {.cdecl, gcsafe.}
    dbus_message_iter_close_container: proc(it, sub: ptr Iter): uint32 {.cdecl, gcsafe.}

    conn: Conn
    thread: Thread[void]
    running, active: Atomic[bool]
    lock: Lock
    lockReady: bool
    gNodes {.guard: lock.}: seq[GlobalMenuNode]
    gRevision {.guard: lock.}: uint32
    gLayoutChanged {.guard: lock.}: bool
    gEvents {.guard: lock.}: seq[GlobalMenuEvent]
    gWake: GlobalMenuWake
    gBusName: string
    regSerial: uint32 ## The pending RegisterWindow call, owned by the thread.

  proc loadDbus(): bool =
    if lib != nil:
      return true
    lib = loadLib("libdbus-1.so.3")
    if lib == nil:
      return false
    template sym(v: untyped) =
      v = cast[typeof(v)](lib.symAddr(astToStr(v)))
      if v == nil:
        lib.unloadLib()
        lib = nil
        return false

    sym dbus_error_init
    sym dbus_error_free
    sym dbus_bus_get_private
    sym dbus_bus_get_unique_name
    sym dbus_bus_add_match
    sym dbus_connection_set_exit_on_disconnect
    sym dbus_connection_read_write
    sym dbus_connection_pop_message
    sym dbus_connection_send
    sym dbus_connection_flush
    sym dbus_connection_close
    sym dbus_connection_unref
    sym dbus_message_unref
    sym dbus_message_get_type
    sym dbus_message_get_path
    sym dbus_message_get_interface
    sym dbus_message_get_member
    sym dbus_message_get_reply_serial
    sym dbus_message_new_method_return
    sym dbus_message_new_error
    sym dbus_message_new_method_call
    sym dbus_message_new_signal
    sym dbus_message_set_auto_start
    sym dbus_message_iter_init
    sym dbus_message_iter_init_append
    sym dbus_message_iter_get_arg_type
    sym dbus_message_iter_get_basic
    sym dbus_message_iter_next
    sym dbus_message_iter_recurse
    sym dbus_message_iter_append_basic
    sym dbus_message_iter_open_container
    sym dbus_message_iter_close_container
    true

  # Writing arguments.

  proc t(c: char): cint =
    cint(ord(c))

  proc appStr(it: ptr Iter, s: string, kind = 's') =
    var c: cstring = s.cstring
    discard dbus_message_iter_append_basic(it, t(kind), addr c)

  proc appI32(it: ptr Iter, v: int32) =
    var x = v
    discard dbus_message_iter_append_basic(it, t('i'), addr x)

  proc appU32(it: ptr Iter, v: uint32) =
    var x = v
    discard dbus_message_iter_append_basic(it, t('u'), addr x)

  proc appBool(it: ptr Iter, v: bool) =
    var x = uint32(ord(v))
    discard dbus_message_iter_append_basic(it, t('b'), addr x)

  template container(it: ptr Iter, kind: char, sig: string, sub, body: untyped) =
    var subIter: Iter
    let sub = addr subIter
    discard dbus_message_iter_open_container(
      it, t(kind), (if sig.len == 0: cstring(nil) else: cstring(sig)), sub
    )
    body
    discard dbus_message_iter_close_container(it, sub)

  proc propNames(n: GlobalMenuNode, id: int32): seq[string] =
    if n.separator:
      result.add "type"
    elif id != 0:
      result.add "label"
      if not n.enabled:
        result.add "enabled"
      if n.toggleState >= 0:
        result.add ["toggle-type", "toggle-state"]
      if n.shortcut.len > 0:
        result.add "shortcut"
    if not n.visible:
      result.add "visible"
    if n.submenu:
      result.add "children-display"

  proc appProp(it: ptr Iter, n: GlobalMenuNode, name: string) =
    case name
    of "type":
      container(it, 'v', "s", v):
        appStr(v, "separator")
    of "label":
      container(it, 'v', "s", v):
        appStr(v, n.label)
    of "enabled":
      container(it, 'v', "b", v):
        appBool(v, n.enabled)
    of "visible":
      container(it, 'v', "b", v):
        appBool(v, n.visible)
    of "toggle-type":
      container(it, 'v', "s", v):
        appStr(v, "checkmark")
    of "toggle-state":
      container(it, 'v', "i", v):
        appI32(v, int32(n.toggleState))
    of "children-display":
      container(it, 'v', "s", v):
        appStr(v, "submenu")
    of "shortcut":
      container(it, 'v', "aas", v):
        container(v, 'a', "as", outer):
          container(outer, 'a', "s", combo):
            for p in n.shortcut:
              appStr(combo, p)
    else:
      discard

  proc appProps(it: ptr Iter, n: GlobalMenuNode, id: int32, wanted: openArray[string]) =
    container(it, 'a', "{sv}", dict):
      for name in propNames(n, id):
        if wanted.len == 0 or name in wanted:
          container(dict, 'e', "", entry):
            appStr(entry, name)
            appProp(entry, n, name)

  proc appItem(
      it: ptr Iter,
      nodes: seq[GlobalMenuNode],
      id: int32,
      depth: int32,
      wanted: openArray[string],
  ) =
    ## A `(ia{sv}av)`: the item, its properties and its children to `depth`
    ## levels (-1 for all).
    container(it, 'r', "", st):
      appI32(st, id)
      appProps(st, nodes[id], id, wanted)
      container(st, 'a', "v", kids):
        if depth != 0:
          for k in nodes[id].kids:
            container(kids, 'v', "(ia{sv}av)", v):
              appItem(v, nodes, k, depth - 1, wanted)

  # Reading arguments.

  proc argType(it: ptr Iter): char =
    char(dbus_message_iter_get_arg_type(it))

  proc readI32(it: ptr Iter): int32 =
    if argType(it) in {'i', 'u'}:
      dbus_message_iter_get_basic(it, addr result)
    discard dbus_message_iter_next(it)

  proc readStr(it: ptr Iter): string =
    if argType(it) in {'s', 'o'}:
      var c: cstring
      dbus_message_iter_get_basic(it, addr c)
      if c != nil:
        result = $c
    discard dbus_message_iter_next(it)

  proc readStrs(it: ptr Iter): seq[string] =
    if argType(it) == 'a':
      var sub: Iter
      dbus_message_iter_recurse(it, addr sub)
      while argType(addr sub) == 's':
        result.add readStr(addr sub)
    discard dbus_message_iter_next(it)

  proc readI32s(it: ptr Iter): seq[int32] =
    if argType(it) == 'a':
      var sub: Iter
      dbus_message_iter_recurse(it, addr sub)
      while argType(addr sub) == 'i':
        result.add readI32(addr sub)
    discard dbus_message_iter_next(it)

  proc str(c: cstring): string =
    (if c == nil: "" else: $c)

  # Serving, on the menu thread.

  const
    MenuIntrospection =
      """<!DOCTYPE node PUBLIC "-//freedesktop//DTD D-BUS Object Introspection 1.0//EN"
 "http://www.freedesktop.org/standards/dbus/1.0/introspect.dtd">
<node>
  <interface name="com.canonical.dbusmenu">
    <property name="Version" type="u" access="read"/>
    <property name="TextDirection" type="s" access="read"/>
    <property name="Status" type="s" access="read"/>
    <property name="IconThemePath" type="as" access="read"/>
    <method name="GetLayout"><arg type="i" direction="in"/><arg type="i" direction="in"/><arg type="as" direction="in"/><arg type="u" direction="out"/><arg type="(ia{sv}av)" direction="out"/></method>
    <method name="GetGroupProperties"><arg type="ai" direction="in"/><arg type="as" direction="in"/><arg type="a(ia{sv})" direction="out"/></method>
    <method name="GetProperty"><arg type="i" direction="in"/><arg type="s" direction="in"/><arg type="v" direction="out"/></method>
    <method name="Event"><arg type="i" direction="in"/><arg type="s" direction="in"/><arg type="v" direction="in"/><arg type="u" direction="in"/></method>
    <method name="EventGroup"><arg type="a(isvu)" direction="in"/><arg type="ai" direction="out"/></method>
    <method name="AboutToShow"><arg type="i" direction="in"/><arg type="b" direction="out"/></method>
    <method name="AboutToShowGroup"><arg type="ai" direction="in"/><arg type="ai" direction="out"/><arg type="ai" direction="out"/></method>
    <signal name="ItemsPropertiesUpdated"><arg type="a(ia{sv})"/><arg type="a(ias)"/></signal>
    <signal name="LayoutUpdated"><arg type="u"/><arg type="i"/></signal>
    <signal name="ItemActivationRequested"><arg type="i"/><arg type="u"/></signal>
  </interface>
  <interface name="org.freedesktop.DBus.Properties">
    <method name="Get"><arg type="s" direction="in"/><arg type="s" direction="in"/><arg type="v" direction="out"/></method>
    <method name="GetAll"><arg type="s" direction="in"/><arg type="a{sv}" direction="out"/></method>
  </interface>
  <interface name="org.freedesktop.DBus.Introspectable">
    <method name="Introspect"><arg type="s" direction="out"/></method>
  </interface>
</node>
"""
    RootIntrospection =
      """<!DOCTYPE node PUBLIC "-//freedesktop//DTD D-BUS Object Introspection 1.0//EN"
 "http://www.freedesktop.org/standards/dbus/1.0/introspect.dtd">
<node><node name="MenuBar"/></node>
"""

  proc send(m: Msg) =
    if m != nil:
      discard dbus_connection_send(conn, m, nil)
      dbus_message_unref(m)

  proc menuProperty(it: ptr Iter, name: string): bool =
    ## The menu object's own properties, not an item's.
    result = true
    case name
    of "Version":
      container(it, 'v', "u", v):
        appU32(v, 3)
    of "TextDirection":
      container(it, 'v', "s", v):
        appStr(v, "ltr")
    of "Status":
      container(it, 'v', "s", v):
        appStr(v, "normal")
    of "IconThemePath":
      container(it, 'v', "as", v):
        container(v, 'a', "s", arr):
          discard
    else:
      result = false

  proc queue(event: GlobalMenuEvent) =
    {.cast(gcsafe).}:
      withLock lock:
        gEvents.add event
      if gWake != nil:
        gWake()

  proc clicked(
      events: var seq[GlobalMenuEvent],
      nodes: seq[GlobalMenuNode],
      id: int32,
      revision: uint32,
  ) =
    ## Queue a click on an item the application can choose.
    if id > 0 and id < nodes.len and not nodes[id].submenu and not nodes[id].separator and
        nodes[id].visible and nodes[id].enabled:
      events.add GlobalMenuEvent(kind: gmeClicked, id: id, revision: revision)

  proc handleCall(m: Msg): bool =
    ## Answer a method call. True when the application has events to read.
    let path = str(dbus_message_get_path(m))
    let iface = str(dbus_message_get_interface(m))
    let member = str(dbus_message_get_member(m))
    var args: Iter
    let hasArgs = dbus_message_iter_init(m, addr args) != 0
    let a = addr args
    var reply = dbus_message_new_method_return(m)
    var r: Iter
    dbus_message_iter_init_append(reply, addr r)
    let ri = addr r
    var ok = true
    if member == "Introspect" and iface in ["", IntroIface]:
      appStr(ri, if path == MenuPath: MenuIntrospection else: RootIntrospection)
    elif member == "Ping":
      discard
    elif path != MenuPath:
      ok = false
    elif iface == PropsIface or (iface == "" and member in ["Get", "GetAll"]):
      case member
      of "Get":
        discard readStr(a)
        ok = hasArgs and menuProperty(ri, readStr(a))
      of "GetAll":
        container(ri, 'a', "{sv}", dict):
          for name in ["Version", "TextDirection", "Status", "IconThemePath"]:
            container(dict, 'e', "", entry):
              appStr(entry, name)
              discard menuProperty(entry, name)
      else:
        ok = false
    elif iface in ["", MenuIface]:
      {.cast(gcsafe).}:
        withLock lock:
          let before = gEvents.len
          case member
          of "GetLayout":
            var parent = readI32(a)
            let depth = readI32(a)
            let wanted = readStrs(a)
            if parent < 0 or parent > gNodes.high:
              parent = 0
            appU32(ri, gRevision)
            appItem(ri, gNodes, parent, depth, wanted)
          of "GetGroupProperties":
            var ids = readI32s(a)
            let wanted = readStrs(a)
            if ids.len == 0:
              for id in 0'i32 .. gNodes.high.int32:
                ids.add id
            container(ri, 'a', "(ia{sv})", arr):
              for id in ids:
                if id >= 0 and id <= gNodes.high:
                  container(arr, 'r', "", st):
                    appI32(st, id)
                    appProps(st, gNodes[id], id, wanted)
          of "GetProperty":
            let id = readI32(a)
            let name = readStr(a)
            ok = id >= 0 and id <= gNodes.high and name in propNames(gNodes[id], id)
            if ok:
              appProp(ri, gNodes[id], name)
          of "Event":
            let id = readI32(a)
            if readStr(a) == "clicked":
              clicked(gEvents, gNodes, id, gRevision)
          of "EventGroup":
            if argType(a) == 'a':
              var arr: Iter
              dbus_message_iter_recurse(a, addr arr)
              while argType(addr arr) == 'r':
                var st: Iter
                dbus_message_iter_recurse(addr arr, addr st)
                let id = readI32(addr st)
                if readStr(addr st) == "clicked":
                  clicked(gEvents, gNodes, id, gRevision)
                discard dbus_message_iter_next(addr arr)
            container(ri, 'a', "i", errs):
              discard
          of "AboutToShow":
            let id = readI32(a)
            if id >= 0 and id <= gNodes.high and gNodes[id].submenu:
              gEvents.add GlobalMenuEvent(
                kind: gmeAboutToShow, id: id, revision: gRevision
              )
            appBool(ri, false)
          of "AboutToShowGroup":
            for id in readI32s(a):
              if id >= 0 and id <= gNodes.high and gNodes[id].submenu:
                gEvents.add GlobalMenuEvent(
                  kind: gmeAboutToShow, id: id, revision: gRevision
                )
            container(ri, 'a', "i", updates):
              discard
            container(ri, 'a', "i", errs):
              discard
          else:
            ok = false
          result = gEvents.len > before
    else:
      ok = false
    if not ok:
      dbus_message_unref(reply)
      reply = dbus_message_new_error(
        m,
        "org.freedesktop.DBus.Error.UnknownMethod",
        cstring("no " & iface & "." & member & " at " & path),
      )
    send(reply)

  proc windowId(): uint32 =
    ## Wayland has no window ids to give, and panels there pair a
    ## registration with a window by its process. The process id also keeps
    ## each application's registration apart on X11 panels that list menus.
    uint32(getpid())

  proc registerWindow() =
    ## Hand the menu to the registrar if one runs; never start one.
    let m = dbus_message_new_method_call(RegName, RegPath, RegName, "RegisterWindow")
    if m != nil:
      dbus_message_set_auto_start(m, 0)
      var it: Iter
      dbus_message_iter_init_append(m, addr it)
      appU32(addr it, windowId())
      appStr(addr it, MenuPath, 'o')
      var serial: uint32
      discard dbus_connection_send(conn, m, addr serial)
      dbus_message_unref(m)
      regSerial = serial

  proc setActive(on: bool) =
    if active.exchange(on) != on:
      queue(GlobalMenuEvent(kind: gmeShownChanged))

  proc handle(m: Msg) =
    case dbus_message_get_type(m)
    of MsgCall:
      if handleCall(m):
        {.cast(gcsafe).}:
          if gWake != nil:
            gWake()
    of MsgReturn, MsgError:
      if regSerial != 0 and dbus_message_get_reply_serial(m) == regSerial:
        regSerial = 0
        setActive(dbus_message_get_type(m) == MsgReturn)
    of MsgSignal:
      if str(dbus_message_get_member(m)) == "NameOwnerChanged":
        var it: Iter
        if dbus_message_iter_init(m, addr it) != 0:
          let name = readStr(addr it)
          discard readStr(addr it)
          let owner = readStr(addr it)
          if name == RegName:
            if owner.len > 0:
              registerWindow()
            else:
              setActive(false)
    else:
      discard

  proc serve() {.thread.} =
    {.cast(gcsafe).}:
      registerWindow()
      dbus_connection_flush(conn)
      while running.load:
        if dbus_connection_read_write(conn, 200) == 0:
          setActive(false) # The bus went away.
          break
        while true:
          let m = dbus_connection_pop_message(conn)
          if m == nil:
            break
          handle(m)
          dbus_message_unref(m)
        var changed = false
        var rev: uint32
        withLock lock:
          if gLayoutChanged:
            changed = true
            rev = gRevision
            gLayoutChanged = false
        if changed:
          let s = dbus_message_new_signal(MenuPath, MenuIface, "LayoutUpdated")
          if s != nil:
            var it: Iter
            dbus_message_iter_init_append(s, addr it)
            appU32(addr it, rev)
            appI32(addr it, 0)
            send(s)
        dbus_connection_flush(conn)

  # The application thread's side.

  proc globalMenuEnabled*(): bool =
    ## Whether the environment allows a global menu (`MERENDA_GLOBAL_MENU`).
    getEnv(GlobalMenuEnv) != "0"

  proc startGlobalMenu*(nodes: sink seq[GlobalMenuNode], wake: GlobalMenuWake): bool =
    ## Connect to the session bus and serve `nodes`. False when the
    ## environment turns the global menu off, or there is no libdbus or
    ## session bus. `wake` is called from the menu thread when events wait.
    if running.load:
      return true
    if not globalMenuEnabled() or not loadDbus():
      return false
    var err: DBusErr
    dbus_error_init(addr err)
    conn = dbus_bus_get_private(0, addr err) # DBUS_BUS_SESSION
    if conn == nil:
      dbus_error_free(addr err)
      return false
    dbus_connection_set_exit_on_disconnect(conn, 0)
    dbus_bus_add_match(
      conn,
      cstring(
        "type='signal',sender='org.freedesktop.DBus'," &
          "interface='org.freedesktop.DBus',member='NameOwnerChanged',arg0='" & RegName &
          "'"
      ),
      addr err,
    )
    dbus_error_free(addr err)
    gBusName = str(dbus_bus_get_unique_name(conn))
    if not lockReady:
      initLock(lock)
      lockReady = true
    withLock lock:
      gNodes = nodes
      inc gRevision
      gEvents.setLen(0)
    gWake = wake
    running.store(true)
    createThread(thread, serve)
    true

  proc updateGlobalMenu*(nodes: sink seq[GlobalMenuNode]) =
    ## Serve `nodes` from now on; the panel is told when they changed.
    if running.load:
      withLock lock:
        if nodes != gNodes:
          gNodes = nodes
          inc gRevision
          gLayoutChanged = true

  proc globalMenuRunning*(): bool =
    running.load

  proc globalMenuActive*(): bool =
    ## Whether a registrar holds the menu, so a global menu shows it.
    running.load and active.load

  proc globalMenuBusName*(): string =
    ## The connection's unique bus name, for tests and diagnostics.
    gBusName

  proc globalMenuRevision*(): uint32 =
    if lockReady:
      withLock lock:
        result = gRevision

  proc takeGlobalMenuEvents*(): seq[GlobalMenuEvent] =
    ## The panel's requests since the last call, in order.
    if running.load:
      withLock lock:
        result = move gEvents
        gEvents = @[]

  proc stopGlobalMenu*() =
    ## Close the connection; a registrar drops the menu with it.
    if running.load:
      running.store(false)
      joinThread(thread)
      dbus_connection_close(conn)
      dbus_connection_unref(conn)
      conn = nil
      active.store(false)
      # No further calls can reach the menu after the worker has joined.
      withLock lock:
        reset gNodes
        reset gEvents
        gLayoutChanged = false
      gWake = nil
      gBusName = ""
      regSerial = 0

else:
  proc globalMenuEnabled*(): bool =
    false

  proc startGlobalMenu*(nodes: sink seq[GlobalMenuNode], wake: GlobalMenuWake): bool =
    false

  proc updateGlobalMenu*(nodes: sink seq[GlobalMenuNode]) =
    discard nodes

  proc globalMenuRunning*(): bool =
    false

  proc globalMenuActive*(): bool =
    false

  proc globalMenuBusName*(): string =
    ""

  proc globalMenuRevision*(): uint32 =
    0

  proc takeGlobalMenuEvents*(): seq[GlobalMenuEvent] =
    discard

  proc stopGlobalMenu*() =
    discard
