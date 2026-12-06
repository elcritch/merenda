## A tmux control-mode client. The UI drains nonblocking pipes on its own thread.
## Each command has one reply block. Notifications are interpreted only outside
## those blocks, since captured terminal text can also start with a percent sign.

import std/[deques, os, osproc, strutils]
when defined(posix):
  import std/posix

type
  TmuxPane* = object
    id*, window*, title*: string
    columns*, rows*, windowPanes*: int
    active*: bool

  Reply = proc(lines: seq[string], success: bool) {.closure.}

  TmuxClient* = ref object
    child: Process
    sessionName*: string
    incoming, outgoing, diagnostic: string
    replies: Deque[Reply]
    guard: string
    replyLines: seq[string]
    replyBytes: int
    clientCommand, listing, listAgain: bool
    onPanes*: proc(panes: seq[TmuxPane]) {.closure.}
    onOutput*: proc(id, bytes: string) {.closure.}

const
  MaxReplyBytes = 64 * 1024 * 1024
  MaxQueuedBytes = 4 * 1024 * 1024

func validId(id: string, prefix: char): bool =
  id.len > 1 and id[0] == prefix and id[1 .. ^1].allCharsInSet(Digits)

proc close*(client: TmuxClient) =
  if client.isNil:
    return
  client.replies.clear()
  client.onPanes = nil
  client.onOutput = nil
  if not client.child.isNil:
    try:
      # Terminate only our local tmux or ssh client. The tmux server owns the panes.
      if client.child.running():
        client.child.kill()
      discard client.child.waitForExit()
    finally:
      client.child.close()
      client.child = nil

func connected*(client: TmuxClient): bool =
  not client.isNil and not client.child.isNil

proc startTmux*(session, host: string, socketPath = "", create = true): TmuxClient =
  ## Attach to `session`. With `create`, start the session if it does not exist.
  ## An empty name always starts a new session that tmux names.
  when defined(posix):
    if '\0' in session or '\0' in host:
      raise newException(ValueError, "Invalid tmux connection target")
    var args: seq[string]
    if socketPath.len > 0:
      args.add ["-S", socketPath]
    args.add "-C"
    if session.len == 0:
      args.add "new-session"
    elif create:
      # -A attaches when a session has exactly this name.
      args.add ["new-session", "-A", "-s", session]
    else:
      args.add ["attach-session", "-t", "=" & session]
    var program = "tmux"
    if host.len > 0:
      program = "ssh"
      var command = "exec tmux"
      for arg in args:
        # zsh expands a leading '=' in an unquoted tmux session target.
        command.add " '" & arg.replace("'", "'\"'\"'") & "'"
      args = @["-T", "-o", "BatchMode=yes", "--", host, command]
    result = TmuxClient(
      sessionName: session,
      child: startProcess(program, args = args, options = {poUsePath}),
    )
    try:
      for fd in [
        result.child.inputHandle, result.child.outputHandle, result.child.errorHandle
      ]:
        let flags = fcntl(fd, F_GETFL)
        if flags < 0 or fcntl(fd, F_SETFL, flags or O_NONBLOCK) < 0:
          raiseOSError(osLastError())
    except:
      result.close()
      raise
  else:
    raise newException(IOError, "Kosmo tmux connections require a POSIX client")

proc command(client: TmuxClient, line: string, reply: Reply = nil) =
  if not client.connected():
    raise newException(IOError, "tmux is disconnected")
  if client.outgoing.len + line.len + 1 > MaxQueuedBytes:
    raise newException(IOError, "tmux input buffer is full")
  client.outgoing.add line & "\n"
  client.replies.addLast(reply)

proc sendInput*(client: TmuxClient, pane, bytes: string): bool =
  if not client.connected() or not pane.validId('%'):
    return
  # Bound each tmux command, and accept a paste in full or decline it in full.
  let overhead = (bytes.len div 256 + 1) * (24 + pane.len)
  if bytes.len > MaxQueuedBytes div 3 or
      client.outgoing.len + 3 * bytes.len + overhead > MaxQueuedBytes:
    return
  for start in countup(0, bytes.high, 256):
    var line = "send-keys -H -t " & pane
    for i in start ..< min(start + 256, bytes.len):
      line.add " " & toHex(ord(bytes[i]), 2)
    client.command(line)
  true

proc resizeWindow*(client: TmuxClient, window: string, columns, rows: int) =
  if window.validId('@') and columns > 1 and rows > 1:
    client.command("refresh-client -C " & window & ":" & $columns & "x" & $rows)

func decodeOutput(text: string): string =
  result = newStringOfCap(text.len)
  var i = 0
  while i < text.len:
    if text[i] == '\\' and i + 3 < text.len and text[i + 1] in {'0' .. '3'} and
        text[i + 2] in {'0' .. '7'} and text[i + 3] in {'0' .. '7'}:
      result.add char(
        (ord(text[i + 1]) - 48) * 64 + (ord(text[i + 2]) - 48) * 8 + ord(text[i + 3]) -
          48
      )
      i += 4
    else:
      result.add text[i]
      inc i

proc listPanes*(client: TmuxClient) =
  ## Request the current session's panes and deliver them through onPanes.
  if client.sessionName.len == 0:
    return
  if client.listing:
    client.listAgain = true
    return
  client.listing = true
  const format =
    "#{pane_id} #{window_id} #{pane_width} #{pane_height} #{window_panes} #{window_active} #{pane_active} #{window_index}.#{pane_index} #{window_name}"
  client.command("list-panes -s -F '" & format & "'") do(lines: seq[string], ok: bool):
    client.listing = false
    if not ok:
      raise newException(IOError, lines.join("\n"))
    var panes: seq[TmuxPane]
    for line in lines:
      let fields = line.split(' ', maxsplit = 8)
      if fields.len != 9 or not fields[0].validId('%') or not fields[1].validId('@'):
        raise newException(IOError, "Invalid tmux pane listing")
      let pane = TmuxPane(
        id: fields[0],
        window: fields[1],
        columns: parseInt(fields[2]),
        rows: parseInt(fields[3]),
        windowPanes: parseInt(fields[4]),
        active: fields[5] == "1" and fields[6] == "1",
        title: fields[7] & " " & fields[8],
      )
      if pane.columns notin 1 .. 10000 or pane.rows notin 1 .. 10000 or
          pane.columns * pane.rows > 4_000_000:
        raise newException(IOError, "Invalid tmux pane dimensions")
      panes.add pane
    if not client.onPanes.isNil:
      client.onPanes(panes)
    if client.listAgain and client.connected():
      client.listAgain = false
      client.listPanes()

proc newWindow*(client: TmuxClient, created: proc(pane: string) {.closure.} = nil) =
  client.command("new-window -P -F '#{pane_id}'") do(lines: seq[string], ok: bool):
    if not ok:
      client.diagnostic = lines.join("\n")
    elif lines.len == 1 and lines[0].validId('%'):
      if not created.isNil:
        created(lines[0])
      client.listPanes()

proc capture*(
    client: TmuxClient, pane: string, deliver: proc(bytes: string) {.closure.}
) =
  if not pane.validId('%'):
    return
  # Queue snapshots before enabling live output. With a full-screen application,
  # tmux stores the covered primary grid separately from history and the live grid.
  var
    alternate: bool
    rows: int
    primary, savedCursor, suffix: string
  const state =
    "#{cursor_y} #{cursor_x} #{alternate_on} #{cursor_flag} #{keypad_cursor_flag} #{bracket_paste_flag} #{mouse_standard_flag} #{mouse_button_flag} #{mouse_all_flag} #{mouse_sgr_flag} #{pane_height} #{alternate_saved_y} #{alternate_saved_x} #{keypad_flag}"
  func position(y, x: string): string =
    # tmux uses UINT_MAX for a missing saved cursor.
    if y.len in 1 .. 5 and x.len in 1 .. 5 and y.allCharsInSet(Digits) and
        x.allCharsInSet(Digits):
      result = "\e[" & $(parseInt(y) + 1) & ";" & $(parseInt(x) + 1) & "H"
  client.command("display-message -p -t " & pane & " '" & state & "'") do(
    lines: seq[string], ok: bool
  ):
    if ok and lines.len == 1:
      let fields = lines[0].split(' ')
      if fields.len == 14:
        rows = parseInt(fields[10])
        alternate = fields[2] == "1"
        savedCursor = position(fields[11], fields[12])
        suffix = position(fields[0], fields[1])
        if fields[3] == "0":
          suffix.add "\e[?25l"
        if fields[13] == "1":
          suffix.add "\e="
        for index, mode in ["1", "2004", "1000", "1002", "1003", "1006"]:
          if fields[4 + index] == "1":
            suffix.add "\e[?" & mode & "h"
  client.command("capture-pane -p -e -a -q -t " & pane) do(lines: seq[string], ok: bool):
    if alternate and ok:
      primary = lines.join("\r\n")
  client.command("capture-pane -p -e -S -10000 -t " & pane) do(
    lines: seq[string], ok: bool
  ):
    if ok:
      if alternate and rows in 1 .. lines.len:
        let history = lines.len - rows
        var screen: string
        for i in 0 ..< history:
          screen.add lines[i] & "\r\n"
        screen.add primary & savedCursor & "\e[?1049h"
        for i in history ..< lines.len:
          if i > history:
            screen.add "\r\n"
          screen.add lines[i]
        deliver(screen & suffix)
      else:
        deliver(lines.join("\r\n") & suffix)
    else:
      client.listPanes()

proc receiveLine(client: TmuxClient, line: string) =
  if client.guard.len > 0:
    if line == "%end " & client.guard or line == "%error " & client.guard:
      let ok = line.startsWith("%end ")
      client.guard = ""
      client.replyBytes = 0
      let lines = move client.replyLines
      if client.clientCommand and client.replies.len > 0:
        let reply = client.replies.popFirst()
        if not reply.isNil:
          reply(lines, ok)
        elif not ok:
          client.diagnostic = lines.join("\n")
      elif not ok:
        raise newException(IOError, lines.join("\n"))
    else:
      client.replyBytes += line.len + 1
      if client.replyBytes > MaxReplyBytes:
        raise newException(IOError, "tmux reply exceeds the capture limit")
      client.replyLines.add line
  elif line.startsWith("%begin "):
    client.guard = line[7 .. ^1]
    client.clientCommand = client.guard.endsWith(" 1")
  elif line.startsWith("%output "):
    let separator = line.find(' ', 8)
    if separator >= 0 and not client.onOutput.isNil:
      client.onOutput(line[8 ..< separator], decodeOutput(line[separator + 1 .. ^1]))
  elif line == "%exit" or line.startsWith("%exit "):
    raise newException(
      IOError,
      if client.diagnostic.len > 0:
        client.diagnostic
      else:
        line.replace("%exit", "tmux detached"),
    )
  elif line.startsWith("%session-changed ") or line.startsWith("%session-renamed "):
    client.command("display-message -p '#{session_name}'") do(
      lines: seq[string], ok: bool
    ):
      if not ok or lines.len != 1 or lines[0].len == 0:
        raise newException(IOError, "Could not read the tmux session name")
      client.sessionName = lines[0]
      client.listPanes()
  elif line.split(' ', maxsplit = 1)[0] in [
    "%window-add", "%window-close", "%window-renamed", "%layout-change",
    "%window-linked", "%window-unlinked", "%unlinked-window-close",
  ]:
    client.listPanes()

proc poll*(client: TmuxClient) =
  ## Pump a bounded amount of data. EOF and protocol failures go to the caller.
  when defined(posix):
    if not client.connected():
      return
    var buffer: array[32768, char]
    for fd in [client.child.errorHandle, client.child.outputHandle]:
      var received = 0
      while received < 512 * 1024:
        let n = posix.read(fd, addr buffer[0], buffer.len)
        if n < 0:
          if errno == EINTR:
            continue
          if errno in [EAGAIN, EWOULDBLOCK]:
            break
          raiseOSError(osLastError())
        if n == 0:
          if fd == client.child.outputHandle:
            raise newException(
              IOError,
              if client.diagnostic.len > 0:
                client.diagnostic.strip()
              else:
                "tmux disconnected",
            )
          break
        received += n
        var chunk = newString(n)
        copyMem(addr chunk[0], addr buffer[0], n)
        if fd == client.child.errorHandle:
          client.diagnostic.add chunk
          if client.diagnostic.len > 8192:
            client.diagnostic = client.diagnostic[^8192 .. ^1]
        else:
          client.incoming.add chunk
          var start = 0
          while true:
            let stop = client.incoming.find('\n', start)
            if stop < 0:
              break
            client.receiveLine(client.incoming[start ..< stop])
            if not client.connected():
              return
            start = stop + 1
          if start > 0:
            client.incoming = client.incoming[start .. ^1]
          if client.incoming.len > MaxReplyBytes:
            raise newException(IOError, "tmux control line exceeds the capture limit")
    if client.outgoing.len > 0:
      let n = posix.write(
        client.child.inputHandle,
        addr client.outgoing[0],
        min(client.outgoing.len, 65536),
      )
      if n > 0:
        client.outgoing = client.outgoing[n .. ^1]
      elif n < 0 and errno notin [EINTR, EAGAIN, EWOULDBLOCK]:
        raiseOSError(osLastError())
