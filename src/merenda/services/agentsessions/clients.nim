## Start local coding clients the same way for chats and catalog probes.
import std/[os, osproc, strtabs]
when defined(posix):
  import std/posix
import ../backgroundprocesses
import ./[types, claudecode, codex]

func clientName*(provider: AgentProvider): string =
  (if provider == apCodex: "codex" else: "claude")

proc startAgentProcess*(
    provider: AgentProvider,
    program, project, directory: string,
    args: openArray[string],
): Process =
  ## Start `program`, or the installed client, in `project` with a
  ## non-blocking standard input. The caller must release the process.
  let name = provider.clientName()
  var program = program
  var extraPath: string
  if program.len == 0:
    program = findExe(name, followSymlinks = false)
    when defined(posix):
      if program.len == 0:
        for folder in [
          getHomeDir() / ".local/bin", "/opt/homebrew/bin", "/usr/local/bin"
        ]:
          if fileExists(folder / name):
            program = folder / name
            extraPath = folder
            break
  if program.len == 0:
    raise newException(IOError, "Could not find " & name & " on PATH")
  let defaultDirectory =
    (if provider == apCodex: codexHome() else: claudeConfigDirectory())
  var environment: StringTableRef
  if extraPath.len > 0 or (directory.len > 0 and directory != defaultDirectory):
    environment = newStringTable(modeCaseSensitive)
    for key, value in envPairs():
      environment[key] = value
    if extraPath.len > 0:
      # GUI launches may also need the adjacent Node executable.
      environment["PATH"] = extraPath & PathSep & getEnv("PATH")
    if directory.len > 0 and directory != defaultDirectory:
      let key = (
        if provider == apCodex: CodexHomeEnvironment
        else: ClaudeConfigDirectoryEnvironment
      )
      environment[key] = directory
  result = startBackgroundProcess(program, args, project, environment)
  when defined(posix):
    let handle = result.inputHandle()
    let flags = fcntl(handle, F_GETFL)
    if flags < 0 or fcntl(handle, F_SETFL, flags or O_NONBLOCK) < 0:
      let error = osLastError()
      releaseProcess(result)
      raiseOSError(error)
