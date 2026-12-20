## A remote project is addressed independently of the services using it.
## One SSH channel carries versioned, newline-delimited service messages.
import std/[json, monotimes, os, osproc, strutils, times]
when defined(posix):
  import std/posix
import ../backgroundprocesses

type
  RemoteProject* = object
    host*, path*: string
    direct*: bool

  ConnectionMode* = enum
    disconnected
    connecting
    persistent
    direct

  MessageStream* = object
    input, output: string
    offset: int

  ProjectConnection* = ref object
    project*: RemoteProject
    lastHandle*: int
    mode*: ConnectionMode
    diagnostic*: string
    process: Process
    stream: MessageStream
    deadline: MonoTime

const
  ProtocolVersion* = 1
  MaxBytes = 64 * 1024 * 1024
  RemotePath =
    "export PATH=\"$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:$PATH\" && "

proc queue*(stream: var MessageStream, message: JsonNode) =
  let line = $message
  if stream.output.len - stream.offset + line.len + 1 > MaxBytes:
    raise newException(IOError, "Remote project message buffer full")
  if stream.offset > 0 and stream.offset >= stream.output.len div 2:
    stream.output = stream.output[stream.offset .. ^1]
    stream.offset = 0
  stream.output.add line
  stream.output.add '\n'

when defined(posix):
  proc nonblocking*(fd: cint) =
    let flags = fcntl(fd, F_GETFL)
    if flags < 0 or fcntl(fd, F_SETFL, flags or O_NONBLOCK) < 0:
      raiseOSError(osLastError())

  proc flush(stream: var MessageStream, output: cint) =
    if stream.offset < stream.output.len:
      let count = posix.write(
        output, addr stream.output[stream.offset], stream.output.len - stream.offset
      )
      if count > 0:
        stream.offset += count
        if stream.offset == stream.output.len:
          stream.output.setLen(0)
          stream.offset = 0
      elif count < 0 and errno notin [EINTR, EAGAIN]:
        raiseOSError(osLastError())

  proc pump*(stream: var MessageStream, input, output: cint): seq[JsonNode] =
    stream.flush(output)
    var buffer: array[65536, char]
    var start = 0
    for attempt in 0 ..< 16:
      let count = posix.read(input, addr buffer[0], buffer.len)
      if count < 0:
        if errno in [EINTR, EAGAIN]:
          break
        raiseOSError(osLastError())
      if count == 0:
        if result.len > 0:
          break
        raise newException(IOError, "Remote connection closed")
      let previous = stream.input.len
      if previous - start + count > MaxBytes:
        raise newException(IOError, "Remote project message too large")
      stream.input.setLen(previous + count)
      copyMem(addr stream.input[previous], addr buffer[0], count)
      for i in previous ..< stream.input.len:
        if stream.input[i] == '\n':
          result.add parseJson(stream.input[start ..< i])
          start = i + 1
    if start > 0:
      stream.input = stream.input[start .. ^1]

proc close*(connection: ProjectConnection) =
  if connection.isNil:
    return
  connection.mode = disconnected
  connection.stream = MessageStream()
  releaseProcess(connection.process)

proc validHost*(host: string): bool =
  host.len > 0 and host[0] != '-' and
    host.allCharsInSet(Letters + Digits + {'@', '.', '-', '_', ':', '%', '[', ']'})

proc sshCommand*(project: RemoteProject, command: string): string =
  "ssh -t -- " & quoteShell(project.host) & " " & quoteShell(RemotePath & command)

proc connect*(connection: ProjectConnection) =
  connection.close()
  connection.diagnostic = ""
  let project = connection.project
  try:
    when defined(posix):
      if not project.host.validHost() or project.path.len == 0 or '\0' in project.path:
        raise newException(ValueError, "Enter an SSH host and a project folder")
      let
        mode = (if project.direct: "--direct" else: "--connect")
        command =
          RemotePath & "exec kosmo-agent-helper " & mode & " " &
          quoteShellPosix(project.path)
      connection.process = startBackgroundProcess(
        "ssh",
        [
          "-T", "-o", "BatchMode=yes", "-o", "ConnectTimeout=12", "-o",
          "ServerAliveInterval=15", "-o", "ServerAliveCountMax=3", "--", project.host,
          command,
        ],
        "",
      )
      nonblocking(connection.process.inputHandle())
      connection.deadline = getMonoTime() + initDuration(seconds = 30)
      connection.mode = connecting
    else:
      raise newException(IOError, "SSH projects require a POSIX client")
  except CatchableError as error:
    connection.close()
    connection.diagnostic = error.msg

proc send*(connection: ProjectConnection, message: JsonNode) =
  if connection.mode in {persistent, direct}:
    try:
      connection.stream.queue(message)
      when defined(posix):
        connection.stream.flush(connection.process.inputHandle())
    except CatchableError as error:
      connection.diagnostic = error.msg
      connection.close()

proc receive*(connection: ProjectConnection): seq[JsonNode] =
  when defined(posix):
    if connection.mode == disconnected:
      return
    let child = connection.process
    try:
      var buffer: array[4096, char]
      let count = readAvailable(child.errorHandle(), buffer)
      if count > 0:
        let previous = connection.diagnostic.len
        connection.diagnostic.setLen(previous + count)
        copyMem(addr connection.diagnostic[previous], addr buffer[0], count)
        if connection.diagnostic.len > 4096:
          connection.diagnostic = connection.diagnostic[^4096 .. ^1]
      if connection.mode == connecting and getMonoTime() >= connection.deadline:
        raise newException(IOError, "Timed out waiting for kosmo-agent-helper")
      result = connection.stream.pump(child.outputHandle(), child.inputHandle())
    except CatchableError as error:
      if connection.mode != connecting or connection.diagnostic.len == 0:
        connection.diagnostic = error.msg
      connection.close()
