## Command-line handling and detached launching for standalone Kosmo.

import std/[options, os, sequtils, sets, strutils, terminal]

import ./lsptcp
from merenda/nimkit/terminal import resolveTerminalFileLocation

when defined(windows):
  import std/[widestrs, winlean]
else:
  import std/posix

const
  KosmoBackgroundFlag* = "--bg"
  KosmoNewFlag* = "--new"
  KosmoAddFlag* = "--add"
  KosmoHelpFlag* = "--help"
  KosmoShortHelpFlag* = "-h"
  KosmoVersionFlag* = "--version"
  KosmoShortVersionFlag* = "-v"
  KosmoDiffFlag* = "--diff"
  KosmoDiffCommandFlag* = "-c"
  KosmoDiffCommandLongFlag* = "--command"
  KosmoLspExecFlag* = "--kosmo-lsp-exec"
  KosmoCodexHookFlag* = "--codex-hook"
  KosmoClaudeHookFlag* = "--claude-hook"
  KosmoCliDiffInputLimit* = 8 * 1024 * 1024
  KosmoUsage* = """
Usage: kosmo [--bg | --new] [--] [file-or-folder ...]
       kosmo [-v | --version]
       kosmo --tmux [session] [--ssh [user@]host]
       kosmo --add folder [folder ...]
       command-producing-diff | kosmo --diff
       kosmo --diff -c 'command-producing-diff'
       command-producing-text | kosmo --file:txt
       kosmo --claude-hook | --codex-hook

File positions: file:line[:column] or 'file(line[, column])'.
Line and column numbers start at 1. Quote parentheses in your shell.

Options:
  --bg        Start a new Kosmo instance detached from the shell.
  --new       Start a new Kosmo instance in the current process.
  --add       Add paths to the existing Kosmo window.
  --tmux [name]
              Open tmux in tabs. Supply a session name to attach to it or
              create it, or omit the name to create a new session.
  --ssh host  Connect to tmux over SSH using configured credentials.
  --diff      Render a unified Git diff read from standard input.
  -c, --command cmd
              With --diff, run cmd in the shell and show its output. Refresh
              re-runs it; Auto-refresh re-runs it every 2 seconds.
  --file:type Open stdin as stdin.type (e.g. --file:txt; maximum 8 MiB).
  --claude-hook, --codex-hook
              Forward an agent hook event from standard input to a
              running Kosmo. Always exits successfully.
  -v, --version  Show the Kosmo version.
  --          Stop parsing options.
  -h, --help  Show this help text.
"""

type KosmoStandaloneCommandLine* = object ## Parsed standalone command-line options.
  background*: bool
  newInstance*: bool
  add*: bool
  help*: bool
  version*: bool
  diff*: bool
  tmux*: bool
  tmuxSession*, sshHost*: string
  diffCommand*: string ## Shell command producing the diff for `--diff -c`.
  stdinName*: string
  errors*: seq[string]
  arguments*: seq[string]
  filePath*: string
  paths*: seq[string]

var kosmoLspLauncherExecutable*: string
  ## Set by the standalone entry point. TCP embedders must provide an executable
  ## that handles KosmoLspExecFlag before starting their application.

proc kosmoLspChildArguments*(command: string): seq[string] =
  ## Pass a server command or TCP endpoint through the dedicated LSP child mode.
  result = @[KosmoLspExecFlag]
  result.add command.splitWhitespace()

when defined(posix):
  proc execLspServer*(arguments: openArray[string]) {.noreturn.} =
    ## Keep only LSP stdio before starting the server command or TCP bridge.
    if arguments.len == 0:
      stderr.writeLine("Kosmo LSP launcher requires a server command")
      exitnow(127)

    var limit: RLimit
    let maximumFd =
      if getrlimit(RLIMIT_NOFILE, limit) == 0 and limit.rlim_cur > 0:
        limit.rlim_cur
      else:
        let openMax = sysconf(SC_OPEN_MAX)
        if openMax > 0: openMax else: 65_536
    for fd in 3 ..< maximumFd:
      discard close(fd.cint)

    if arguments[0].startsWith("tcp://"):
      if arguments.len != 1:
        stderr.writeLine("Kosmo TCP LSP endpoint does not accept command arguments")
        exitnow(127)
      runLspTcpChild(arguments[0])

    let commandArguments = allocCStringArray(arguments)
    discard execvp(arguments[0].cstring, commandArguments)
    stderr.writeLine("Could not start LSP server: " & $osLastError())
    exitnow(127)

type KosmoCliPathResolution* = object
  ## Absolute path arguments, retaining any source position for local opening
  ## or transport to another process.
  paths*: seq[string]
  errors*: seq[string]

proc parseKosmoCommandLine*(arguments: openArray[string]): KosmoStandaloneCommandLine =
  ## Parse standalone Kosmo options while retaining every non-option argument.
  var
    optionsEnded: bool
    hasFilePath: bool
    expectsDiffCommand: bool
    acceptsTmuxName: bool
    expectsSshHost: bool
  for argument in arguments:
    if acceptsTmuxName:
      acceptsTmuxName = false
      if not argument.startsWith("-"):
        if argument.len == 0:
          result.errors.add "A tmux session name cannot be empty"
        result.tmuxSession = argument
        continue
    if expectsSshHost:
      expectsSshHost = false
      if argument.len == 0 or argument.startsWith("-"):
        result.errors.add "--ssh requires a value"
      else:
        result.sshHost = argument
    elif expectsDiffCommand:
      expectsDiffCommand = false
      if argument.len == 0:
        result.errors.add "-c requires a command"
      result.diffCommand = argument
    elif optionsEnded:
      result.arguments.add argument
      if not hasFilePath:
        result.filePath = argument
        hasFilePath = true
      result.paths.add argument
    else:
      case argument
      of "--":
        optionsEnded = true
        result.arguments.add argument
      of "--tmux":
        if result.tmux:
          result.errors.add "Specify --tmux only once"
        result.tmux = true
        acceptsTmuxName = true
      of "--ssh":
        if result.sshHost.len > 0:
          result.errors.add "Specify --ssh only once"
        expectsSshHost = true
      of KosmoBackgroundFlag:
        result.background = true
      of KosmoNewFlag:
        result.newInstance = true
      of KosmoAddFlag:
        result.add = true
      of KosmoHelpFlag, KosmoShortHelpFlag:
        result.help = true
      of KosmoVersionFlag, KosmoShortVersionFlag:
        result.version = true
      of KosmoDiffFlag:
        result.diff = true
      of KosmoDiffCommandFlag, KosmoDiffCommandLongFlag:
        if result.diffCommand.len > 0:
          result.errors.add "Specify -c only once"
        expectsDiffCommand = true
      of "--file":
        result.errors.add "Use --file:type, for example --file:txt"
      else:
        if argument.startsWith("--file:"):
          let fileType = argument[7 .. ^1]
          if fileType.len == 0 or fileType.len > 64 or
              fileType.anyIt(
                it notin {'a' .. 'z', 'A' .. 'Z', '0' .. '9', '_', '-', '.'}
              ) or fileType[0] == '.' or fileType[^1] == '.' or ".." in fileType:
            result.errors.add "--file:type requires a file extension such as txt or log"
          elif result.stdinName.len > 0:
            result.errors.add "Specify --file:type only once"
          else:
            result.stdinName = "stdin." & fileType
          continue
        result.arguments.add argument
        if not hasFilePath:
          result.filePath = argument
          hasFilePath = true
        result.paths.add argument
  if expectsSshHost:
    result.errors.add "--ssh requires a value"
  if result.sshHost.len > 0 and not result.tmux:
    result.errors.add "--ssh requires --tmux"
  if result.tmux and
      (result.add or result.diff or result.stdinName.len > 0 or result.paths.len > 0):
    result.errors.add "--tmux cannot be combined with paths, --add, --diff, or --file"
  if expectsDiffCommand:
    result.errors.add "-c requires a command"
  if result.diffCommand.len > 0 and not result.diff:
    result.errors.add "-c requires --diff"
  if result.stdinName.len > 0 and (result.diff or result.paths.len > 0):
    result.errors.add "--file cannot be combined with --diff or file/folder arguments"
  if result.add and result.stdinName.len > 0:
    result.errors.add "--add cannot be combined with --file:type"
  if result.add and result.diff:
    result.errors.add "--add cannot be combined with --diff"
  if result.add and result.paths.len == 0:
    result.errors.add "--add requires at least one file or folder path"
  if result.background and result.newInstance:
    result.errors.add "--bg and --new cannot be combined"

func reusesRunningInstance*(commandLine: KosmoStandaloneCommandLine): bool =
  ## New-instance options must skip the CLI transport in this process.
  not (commandLine.background or commandLine.newInstance)

proc kosmoBackgroundChildArguments*(paths: openArray[string], add: bool): seq[string] =
  ## The detached child must start its own instance, even when one is running.
  result.add KosmoNewFlag
  if add:
    result.add KosmoAddFlag
  if paths.len > 0:
    result.add "--"
    result.add paths

proc resolveKosmoCliPaths*(
    paths: openArray[string], workingDirectory = getCurrentDir()
): KosmoCliPathResolution =
  ## Resolve CLI paths against the invoking shell. Existing directories and
  ## regular files are accepted; a missing file is accepted when its parent
  ## directory exists. Missing directory-shaped paths are rejected.
  var seen = initHashSet[string]()
  for original in paths:
    if original.len == 0:
      result.errors.add "Kosmo cannot open an empty path"
      continue
    let path = normalizedPath(absolutePath(original.expandTilde(), workingDirectory))
    let directoryShaped = original[^1] in {DirSep, AltSep}
    let location =
      resolveTerminalFileLocation(path, workingDirectory, allowMissing = true)
    if dirExists(path) or (
      not directoryShaped and location.isSome and
      dirExists(location.get().path.parentDir())
    ):
      if path notin seen:
        seen.incl path
        result.paths.add path
    elif directoryShaped:
      result.errors.add "Kosmo project folder does not exist: " & path
    else:
      result.errors.add "Kosmo cannot open path: " & path

proc kosmoCliInputIsTerminal*(): bool =
  ## Return whether `--diff` would read interactively instead of from a pipe.
  stdin.isatty()

proc readKosmoCliText*(input: File, maxBytes = KosmoCliDiffInputLimit): string =
  ## Read stdin through EOF, preserving bytes and enforcing the input limit.
  const ChunkSize = 64 * 1024
  var buffer: array[ChunkSize, char]
  while true:
    let count = input.readChars(buffer)
    if count == 0:
      break
    if result.len + count > maxBytes:
      raise newException(ValueError, "Kosmo stdin input exceeds the size limit")
    let start = result.len
    result.setLen(start + count)
    copyMem(addr result[start], addr buffer[0], count)

proc readKosmoCliDiff*(input: File, maxBytes = KosmoCliDiffInputLimit): string =
  ## Read a bounded diff payload, including an empty diff from a clean work tree.
  input.readKosmoCliText(maxBytes)

when defined(windows):
  const CreateNewProcessGroup = 0x00000200'i32

  proc launchKosmoInBackground*(
      executable: string, arguments: openArray[string], workingDirectory: string
  ) =
    ## Launch Kosmo without a console or a parent process-group dependency.
    var
      security = SECURITY_ATTRIBUTES(
        nLength: sizeof(SECURITY_ATTRIBUTES).int32, bInheritHandle: 1
      )
      startupInfo =
        STARTUPINFO(cb: sizeof(STARTUPINFO).int32, dwFlags: STARTF_USESTDHANDLES)
      processInfo: PROCESS_INFORMATION
      commandParts = @[executable]
    commandParts.add arguments
    let nullHandle = createFileW(
      newWideCString("NUL"),
      GENERIC_READ or GENERIC_WRITE,
      FILE_SHARE_READ or FILE_SHARE_WRITE,
      addr security,
      OPEN_EXISTING,
      FILE_ATTRIBUTE_NORMAL,
      Handle(0),
    )
    if nullHandle == INVALID_HANDLE_VALUE:
      raiseOSError(osLastError(), "Could not open NUL for detached Kosmo")
    defer:
      discard closeHandle(nullHandle)

    startupInfo.hStdInput = nullHandle
    startupInfo.hStdOutput = nullHandle
    startupInfo.hStdError = nullHandle
    let commandLine = newWideCString(quoteShellCommand(commandParts))
    if createProcessW(
      newWideCString(executable),
      commandLine,
      nil,
      nil,
      1,
      DETACHED_PROCESS or CreateNewProcessGroup or CREATE_UNICODE_ENVIRONMENT,
      nil,
      newWideCString(workingDirectory),
      startupInfo,
      processInfo,
    ) == 0:
      raiseOSError(osLastError(), "Could not start detached Kosmo")
    discard closeHandle(processInfo.hThread)
    discard closeHandle(processInfo.hProcess)

else:
  proc exitBackgroundChild(errorFd: cint) {.noreturn.} =
    let errorCode = errno
    discard write(errorFd, addr errorCode, sizeof(errorCode))
    exitnow(1)

  proc launchKosmoInBackground*(
      executable: string, arguments: openArray[string], workingDirectory: string
  ) =
    ## Double-fork, start a new session, and redirect standard streams before
    ## executing Kosmo. The immediate child is reaped to avoid a zombie.
    var errorPipe: array[0 .. 1, cint]
    if pipe(errorPipe) != 0:
      raiseOSError(osLastError(), "Could not create detached Kosmo error pipe")
    if fcntl(errorPipe[1], F_SETFD, FD_CLOEXEC) == -1:
      discard close(errorPipe[0])
      discard close(errorPipe[1])
      raiseOSError(osLastError(), "Could not configure detached Kosmo error pipe")

    var commandParts = @[executable]
    commandParts.add arguments
    let commandArguments = allocCStringArray(commandParts)
    defer:
      deallocCStringArray(commandArguments)

    let child = fork()
    if child < 0:
      discard close(errorPipe[0])
      discard close(errorPipe[1])
      raiseOSError(osLastError(), "Could not fork detached Kosmo")
    if child == 0:
      discard close(errorPipe[0])
      if setsid() == Pid(-1):
        exitBackgroundChild(errorPipe[1])
      let grandchild = fork()
      if grandchild < 0:
        exitBackgroundChild(errorPipe[1])
      if grandchild > 0:
        exitnow(0)

      let nullFd = open("/dev/null", O_RDWR)
      if nullFd < 0:
        exitBackgroundChild(errorPipe[1])
      for standardFd in 0 .. 2:
        if dup2(nullFd, standardFd.cint) < 0:
          exitBackgroundChild(errorPipe[1])
      if nullFd > 2:
        discard close(nullFd)
      if chdir(workingDirectory) != 0:
        exitBackgroundChild(errorPipe[1])
      discard execv(executable, commandArguments)
      exitBackgroundChild(errorPipe[1])

    discard close(errorPipe[1])
    var childStatus: cint
    if waitpid(child, childStatus, 0) < 0:
      discard close(errorPipe[0])
      raiseOSError(osLastError(), "Could not reap detached Kosmo launcher")
    var launchError: cint
    let bytesRead = read(errorPipe[0], addr launchError, sizeof(launchError))
    discard close(errorPipe[0])
    if bytesRead == sizeof(launchError):
      raiseOSError(OSErrorCode(launchError), "Could not start detached Kosmo")
    if bytesRead < 0:
      raiseOSError(osLastError(), "Could not read detached Kosmo launch status")
    if bytesRead != 0 or childStatus != 0:
      raise newException(OSError, "Detached Kosmo launcher exited unexpectedly")

proc launchKosmoInBackground*(arguments: openArray[string]) =
  ## Relaunch this Kosmo executable from the current working directory.
  let executable = getAppFilename()
  if executable.len == 0:
    raise newException(OSError, "Could not determine the Kosmo executable")
  launchKosmoInBackground(executable, arguments, getCurrentDir())
