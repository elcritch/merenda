## Bounded, fully reaped subprocesses for background work.

import std/[monotimes, os, osproc, times, strtabs]
when defined(posix):
  import std/posix
elif defined(windows):
  import winim/lean

type BackgroundCommandResult* = object
  output*: string
  exitCode*: int
  outputLimitExceeded*: bool

proc releaseProcess*(process: var Process) =
  if process.isNil:
    return
  try:
    if process.running():
      try:
        process.terminate()
      except OSError:
        if process.running():
          process.kill()
      if process.waitForExit(100) == -1:
        process.kill()
    discard process.waitForExit()
  finally:
    process.close()
    process = nil

proc startBackgroundProcess*(
    executable: string,
    args: openArray[string],
    workingDirectory: string,
    environment: StringTableRef = nil,
): Process =
  ## The caller owns the child and must call releaseProcess on every exit.
  try:
    when defined(posix):
      if workingDirectory.len > 0:
        # osproc's posix_spawn path temporarily changes the parent's cwd and
        # can fail before restoring it. env changes only the child's directory
        # and replaces itself with our command, preserving one process to reap.
        var arguments = @["-C", workingDirectory, "--", executable]
        arguments.add args
        result = startProcess(
          "/usr/bin/env", args = arguments, env = environment, options = {}
        )
      else:
        result = startProcess(
          executable, args = args, env = environment, options = {poUsePath}
        )
    else:
      result = startProcess(
        executable,
        workingDir = workingDirectory,
        args = args,
        env = environment,
        options = {poUsePath, poStdErrToStdOut},
      )
    when defined(posix):
      # Nim's POSIX osproc closes stdout and stderr separately. Keep them as
      # distinct pipes so merged handles cannot be closed twice after reuse.
      for output in [result.outputHandle(), result.errorHandle()]:
        let flags = fcntl(output, F_GETFL)
        if flags < 0 or fcntl(output, F_SETFL, flags or O_NONBLOCK) < 0:
          raiseOSError(osLastError())
  except CatchableError:
    releaseProcess(result)
    raise

proc readAvailable*(handle: FileHandle, buffer: var openArray[char]): int =
  ## Read one chunk without waiting for the child to produce more output.
  when defined(posix):
    while true:
      result = posix.read(handle, addr buffer[0], buffer.len).int
      if result >= 0:
        return
      if errno == EAGAIN:
        return 0
      if errno != EINTR:
        raiseOSError(osLastError())
  elif defined(windows):
    var available, bytesRead: DWORD
    if PeekNamedPipe(cast[HANDLE](handle), nil, 0, nil, addr available, nil) != 0 and
        available > 0:
      if ReadFile(
        cast[HANDLE](handle),
        addr buffer[0],
        min(available.int, buffer.len).DWORD,
        addr bytesRead,
        nil,
      ) == 0:
        raiseOSError(osLastError())
      result = bytesRead.int

proc runBackgroundCommand*(
    executable: string,
    args: openArray[string],
    workingDirectory = "",
    timeoutMilliseconds: Positive = 10_000,
    cancelled: proc(): bool {.closure, gcsafe.} = nil,
    maxOutputBytes: Natural = 128 * 1024 * 1024,
    environment: StringTableRef = nil,
    diagnosticName = "Background command",
): BackgroundCommandResult =
  ## Execute arguments directly, drain bounded output, and reap on every exit.
  ## On POSIX stdout and stderr are drained separately, so their relative order
  ## in the combined output is not guaranteed.
  result.exitCode = -1
  var process: Process
  try:
    if not cancelled.isNil and cancelled():
      raise newException(IOError, diagnosticName & " cancelled")
    process = startBackgroundProcess(executable, args, workingDirectory, environment)
    when defined(posix):
      let handles = [process.outputHandle(), process.errorHandle()]
    else:
      let handles = [process.outputHandle()]
    let deadline = getMonoTime() + initDuration(milliseconds = timeoutMilliseconds)
    var buffer: array[16_384, char]
    var exited = false
    while true:
      if not cancelled.isNil and cancelled():
        raise newException(IOError, diagnosticName & " cancelled")
      var received = false
      for output in handles:
        let count = readAvailable(output, buffer)
        if count > 0:
          received = true
          if maxOutputBytes > 0 and result.output.len + count > maxOutputBytes:
            result.outputLimitExceeded = true
            raise newException(
              IOError, diagnosticName & " output exceeded the configured limit"
            )
          let offset = result.output.len
          result.output.setLen(offset + count)
          copyMem(addr result.output[offset], addr buffer[0], count)
      if not received:
        if exited:
          result.exitCode = process.waitForExit()
          break
        elif not process.running():
          # Drain again after observing exit to include the child's final output.
          exited = true
        else:
          sleep(5)
      if getMonoTime() >= deadline:
        raise newException(IOError, diagnosticName & " timed out")
  except CatchableError:
    result.output = getCurrentExceptionMsg()
    result.exitCode = -1
  finally:
    try:
      releaseProcess(process)
    except CatchableError:
      result.output =
        "Unable to release " & diagnosticName & " process: " & getCurrentExceptionMsg()
      result.exitCode = -1
