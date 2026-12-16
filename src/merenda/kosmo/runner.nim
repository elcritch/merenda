## Standalone Kosmo process startup and command-line dispatch.

import std/[options, os]

import ../services/agentsessions/sessions
import ./[application, cli, cliopen]
when defined(windows):
  import std/strutils
  import ./lsptcp

proc runKosmo*(paths: openArray[string], add = false) =
  ## Run Kosmo as a standalone NimKit text-editor application.
  if paths.len == 0:
    runKosmoRequest(none(KosmoCliOpenRequest))
  else:
    runKosmoRequest(
      some(
        KosmoCliOpenRequest(
          requestId: randomIdentifier(), kind: kcrOpenPaths, add: add, paths: @paths
        )
      )
    )

proc runKosmoDiff*(content: string, workingDirectory = getCurrentDir()) =
  ## Run Kosmo with a static Git Diff view populated from standard input.
  runKosmoRequest(
    some(
      KosmoCliOpenRequest(
        requestId: randomIdentifier(),
        kind: kcrShowDiff,
        workingDirectory: workingDirectory,
        diffText: content,
      )
    )
  )

proc runKosmoDiffCommand*(command: string, workingDirectory = getCurrentDir()) =
  ## Run Kosmo with a Git Diff view that shows and refreshes `command`'s output.
  runKosmoRequest(
    some(
      KosmoCliOpenRequest(
        requestId: randomIdentifier(),
        kind: kcrShowDiffCommand,
        workingDirectory: workingDirectory,
        diffCommand: command,
      )
    )
  )

proc runKosmo*(filePath = "") =
  ## Compatibility overload for callers opening one initial path.
  if filePath.len > 0:
    runKosmo([filePath])
  else:
    runKosmo(newSeq[string]())

proc forwardAgentHook(provider: AgentProvider) =
  ## Relay a hook event without ever blocking or failing the agent session.
  try:
    let event =
      parseAgentHookEvent(stdin.readKosmoCliText(KosmoCliMaxDiffBytes), provider)
    let kind = (if provider == apClaude: kcrClaudeEvent else: kcrCodexEvent)
    discard sendAgentEventToRunningKosmo(kind, event.toJson())
  except CatchableError:
    discard

proc reportCliErrors(errors: openArray[string]) =
  for message in errors:
    stderr.writeLine(message)

proc runKosmoMain*() =
  ## Dispatch Kosmo's standalone command line.
  let arguments = commandLineParams()
  when defined(posix):
    if arguments.len > 0 and arguments[0] == KosmoLspExecFlag:
      execLspServer(arguments[1 .. ^1])
  else:
    if arguments.len == 2 and arguments[0] == KosmoLspExecFlag and
        arguments[1].startsWith("tcp://"):
      runLspTcpChild(arguments[1])
  if arguments.len == 1 and arguments[0] in [KosmoClaudeHookFlag, KosmoCodexHookFlag]:
    forwardAgentHook(if arguments[0] == KosmoClaudeHookFlag: apClaude else: apCodex)
    return
  kosmoLspLauncherExecutable = getAppFilename()
  let commandLine = parseKosmoCommandLine(arguments)
  if commandLine.help:
    echo KosmoUsage
  elif commandLine.version:
    echo KosmoVersion
  elif commandLine.errors.len > 0:
    reportCliErrors(commandLine.errors)
    quit(1)
  elif commandLine.tmux:
    let session = commandLine.tmuxSession
    let host = commandLine.sshHost
    if commandLine.background:
      var args = @[KosmoNewFlag, "--tmux"]
      if session.len > 0:
        args.add session
      if host.len > 0:
        args.add ["--ssh", host]
      launchKosmoInBackground(args)
      return
    if commandLine.reusesRunningInstance():
      let response = attachTmuxInRunningKosmo(session, host)
      if response.delivered:
        reportCliErrors(response.errors)
        quit(if response.errors.len == 0: 0 else: 1)
    runKosmoRequest(
      some(
        KosmoCliOpenRequest(
          requestId: randomIdentifier(),
          kind: kcrAttachTmux,
          tmuxSession: session,
          sshHost: host,
        )
      )
    )
  elif commandLine.stdinName.len > 0:
    if commandLine.background:
      stderr.writeLine("Kosmo --bg cannot detach piped --file input; use --new")
      quit(1)
    if kosmoCliInputIsTerminal():
      stderr.writeLine("Kosmo --file reads text from standard input")
      quit(1)
    var content: string
    try:
      content = stdin.readKosmoCliText()
    except CatchableError as error:
      stderr.writeLine(error.msg)
      quit(1)
    let directory = getCurrentDir()
    if commandLine.reusesRunningInstance():
      let response = openStdinInRunningKosmo(commandLine.stdinName, content, directory)
      if response.delivered:
        reportCliErrors(response.errors)
        quit(if response.errors.len == 0: 0 else: 1)
    runKosmoRequest(
      some(
        KosmoCliOpenRequest(
          requestId: randomIdentifier(),
          kind: kcrOpenStdin,
          stdinName: commandLine.stdinName,
          stdinText: content,
          workingDirectory: directory,
        )
      )
    )
  elif commandLine.diff and commandLine.diffCommand.len > 0:
    if commandLine.background:
      stderr.writeLine("Kosmo --bg cannot be combined with --diff -c; use --new")
      quit(1)
    if commandLine.paths.len > 0:
      stderr.writeLine("Kosmo --diff does not accept file or folder arguments")
      quit(1)
    let workingDirectory = getCurrentDir()
    if commandLine.reusesRunningInstance():
      let response =
        showDiffCommandInRunningKosmo(commandLine.diffCommand, workingDirectory)
      if response.delivered:
        reportCliErrors(response.errors)
        quit(if response.errors.len == 0: 0 else: 1)
    runKosmoDiffCommand(commandLine.diffCommand, workingDirectory)
  elif commandLine.diff:
    if commandLine.background:
      stderr.writeLine("Kosmo --bg cannot detach piped --diff input; use --new")
      quit(1)
    if commandLine.paths.len > 0:
      stderr.writeLine("Kosmo --diff does not accept file or folder arguments")
      quit(1)
    if kosmoCliInputIsTerminal():
      stderr.writeLine("Kosmo --diff reads a unified Git diff from standard input")
      quit(1)
    var content: string
    try:
      content = stdin.readKosmoCliDiff()
    except CatchableError as error:
      stderr.writeLine(error.msg)
      quit(1)
    let workingDirectory = getCurrentDir()
    if commandLine.reusesRunningInstance():
      let response = showDiffInRunningKosmo(content, workingDirectory)
      if response.delivered:
        reportCliErrors(response.errors)
        quit(if response.errors.len == 0: 0 else: 1)
    runKosmoDiff(content, workingDirectory)
  else:
    let paths = resolveKosmoCliPaths(commandLine.paths)
    if paths.errors.len > 0:
      reportCliErrors(paths.errors)
      quit(1)
    if paths.paths.len > 0 and commandLine.reusesRunningInstance():
      let response = openInRunningKosmo(paths.paths, add = commandLine.add)
      if response.delivered:
        reportCliErrors(response.errors)
        quit(if response.errors.len == 0: 0 else: 1)
    if commandLine.background:
      launchKosmoInBackground(
        kosmoBackgroundChildArguments(paths.paths, commandLine.add)
      )
    else:
      runKosmo(paths.paths, commandLine.add)
