## SSH entry point. The relay owns only the SSH pipes. A private Unix socket
## keeps the project service independent of individual SSH connections.
when not defined(posix):
  {.error: "kosmo-agent-helper requires a POSIX host".}

import std/[monotimes, nativesockets, net, os, posix, sha1, times]
import merenda/services/remote/projects
import ./host
from merenda/services/agentsessions import AgentProvider

proc serve*(
    project: string,
    listener: Socket = nil,
    reason = "",
    programs: array[AgentProvider, string] = default(array[AgentProvider, string]),
) =
  let service = initHost(project, not listener.isNil, reason, programs)
  defer:
    service.close()
  var
    peer: Socket
    idleSince = getMonoTime()
    input = 0.cint
    output = 1.cint
  if listener.isNil:
    nonblocking(input)
    nonblocking(output)
    service.attach()
  while true:
    var accepting = false
    if listener.isNil:
      sleep(10)
    else:
      var ready = @[listener.getFd()]
      if not peer.isNil:
        ready.add peer.getFd()
      let timeout = (if service.active() or service.attached: 10 else: 500)
      accepting = selectRead(ready, timeout) > 0 and listener.getFd() in ready

    # Process hangups before accepting a new controller. A relay can exit and
    # be replaced while both the listener and the old socket are readable.
    if service.attached:
      try:
        for message in service.stream.pump(input, output):
          service.dispatch(message)
      except CatchableError:
        service.attached = false
    service.tick()
    if not service.attached:
      if listener.isNil:
        break
      if not peer.isNil:
        peer.close()
        peer = nil
    if accepting:
      var channel: owned(Socket)
      listener.accept(channel)
      if not peer.isNil:
        try:
          channel.send(
            "{\"method\":\"error\",\"message\":\"This project already has an attached Kosmo tab.\"}\n"
          )
        except OSError:
          discard # The second controller already disconnected.
        channel.close()
      else:
        peer = channel
        input = peer.getFd().cint
        output = input
        nonblocking(input)
        service.attach()
    if service.attached or service.active():
      idleSince = getMonoTime()
    elif getMonoTime() - idleSince >= initDuration(minutes = 5):
      break

proc relay(socket: Socket) =
  let fd = socket.getFd().cint
  var
    fds = [TPollfd(fd: 0, events: POLLIN), TPollfd(fd: fd, events: POLLIN)]
    buffer: array[65536, char]
  while true:
    if poll(addr fds[0], 2, -1) < 0:
      if errno == EINTR:
        continue
      raiseOSError(osLastError())
    for item in fds:
      if item.revents == 0:
        continue
      let count = posix.read(item.fd, addr buffer[0], buffer.len)
      if count <= 0:
        return
      let dest = (if item.fd == 0: fd else: 1.cint)
      var written = 0
      while written < count:
        let n = posix.write(dest, addr buffer[written], count - written)
        if n <= 0:
          return
        written += n

proc localSocket*(): Socket =
  newSocket(
    Domain.AF_UNIX, SockType.SOCK_STREAM, nativesockets.IPPROTO_NONE, buffered = false
  )

proc endpoint*(project: string): string =
  let directory = getHomeDir() / ".kosmo-agent"
  if posix.mkdir(directory.cstring, Mode(0o700)) != 0 and errno != EEXIST:
    raiseOSError(osLastError())
  var info: Stat
  if lstat(directory.cstring, info) != 0 or not S_ISDIR(info.st_mode) or
      info.st_uid != getuid() or (info.st_mode and Mode(0o077)) != 0:
    raise newException(
      IOError, "The helper needs a private ~/.kosmo-agent directory (0700)"
    )
  result = directory / ("v" & $ProtocolVersion & "-" & $secureHash(project) & ".sock")
  if result.len >= 104:
    raise newException(IOError, "Project socket path too long")

proc attachProject(
    project, path: string, programs: array[AgentProvider, string]
): Socket =
  # Serialize stale socket cleanup and startup. Bind before forking so the
  # first relay can connect immediately, before any worker threads start.
  let lock = posix.open((path & ".lock").cstring, O_CREAT or O_RDWR, Mode(0o600))
  if lock < 0:
    raiseOSError(osLastError())
  defer:
    discard posix.close(lock)
  if lockf(lock, F_LOCK, 0) != 0:
    raiseOSError(osLastError())
  result = localSocket()
  try:
    result.connectUnix(path)
    return
  except OSError as error:
    result.close()
    if error.errorCode notin [ECONNREFUSED, ENOENT]:
      raise
  let listener = localSocket()
  defer:
    listener.close()
  discard unlink(path.cstring)
  listener.bindUnix(path)
  var pid: Pid
  try:
    listener.listen(4)
    pid = fork()
    if pid < 0:
      raiseOSError(osLastError())
  except OSError:
    discard unlink(path.cstring)
    raise
  if pid == 0:
    discard posix.close(lock)
    if setsid() < 0:
      exitnow(1)
    let nullFd = posix.open("/dev/null", O_RDWR)
    for fd in 0.cint .. 2.cint:
      if dup2(nullFd, fd) < 0:
        exitnow(1)
    discard posix.close(nullFd)
    try:
      serve(project, listener, programs = programs)
    finally:
      discard unlink(path.cstring)
      exitnow(0)
  result = localSocket()
  result.connectUnix(path)

proc runHelper*(
    args: seq[string],
    programs: array[AgentProvider, string] = default(array[AgentProvider, string]),
) =
  discard posix.signal(SIGPIPE, SIG_IGN)
  if args.len != 2 or args[0] notin ["--direct", "--connect"]:
    raise
      newException(ValueError, "Usage: kosmo-agent-helper --connect|--direct PROJECT")
  let project = absolutePath(args[1].expandTilde()).normalizedPath()
  if not dirExists(project):
    raise newException(IOError, "Missing remote folder: " & project)
  if args[0] == "--direct":
    serve(project, programs = programs)
    return
  var path: string
  try:
    path = endpoint(project)
  except CatchableError as error:
    serve(project, reason = error.msg, programs = programs)
    return
  var channel: Socket
  try:
    channel = attachProject(project, path, programs)
  except OSError as error:
    # Never switch modes when an existing server might own a running turn.
    var info: Stat
    if lstat(path.cstring, info) == 0 or errno != ENOENT:
      raise
    serve(project, reason = error.msg, programs = programs)
    return
  defer:
    channel.close()
  relay(channel)

when isMainModule:
  try:
    runHelper(commandLineParams())
  except CatchableError as error:
    quit(error.msg, QuitFailure)
