## MCP stdio server for Merenda development control; no GUI dependencies.
##
## Reads one JSON-RPC message per line from stdin and writes each reply as one
## line to stdout. Diagnostics go to stderr so stdout stays protocol-only.
import std/[os, strutils]
import merenda/nimkit/devcontrol
import merenda/nimkit/devcontrol/mcp

const Usage = """Usage: merenda-mcp [--pid PID | --socket PATH] [--timeout MS]
Serves Merenda development-control tools over MCP stdio.
  --pid PID         Default target app by process ID
  --socket PATH     Default target app by socket path
  --timeout MS      Deadline for each app request (default 15000)
Tools can also name a target with their own pid or socket argument.
"""

proc main() =
  let arguments = commandLineParams()
  var socketPath: string
  var timeout = 15000
  var targets = 0
  var index = 0
  proc value(): string =
    inc index
    if index >= arguments.len:
      raise newException(ValueError, "Missing option value")
    arguments[index]

  while index < arguments.len:
    case arguments[index]
    of "--help", "-h":
      echo Usage
      return
    of "--pid":
      let pid = parseInt(value())
      if pid <= 0:
        raise newException(ValueError, "PID must be positive")
      socketPath = devSocketPath(pid.Positive)
      inc targets
    of "--socket":
      socketPath = value()
      inc targets
    of "--timeout":
      timeout = parseInt(value())
      if timeout <= 0:
        raise newException(ValueError, "Timeout must be positive")
    else:
      raise newException(
        ValueError, "Unexpected argument: " & arguments[index] & "\n" & Usage
      )
    inc index
  if targets > 1:
    raise newException(ValueError, "Specify at most one --pid or --socket")

  let server = newMcpServer(socketPath, timeout)
  var line: string
  while stdin.readLine(line):
    if line.strip().len == 0:
      continue
    let reply = server.handleMcpMessage(line)
    if reply.len > 0:
      stdout.write(reply)
      stdout.write('\n')
      stdout.flushFile()

when isMainModule:
  try:
    main()
  except CatchableError as error:
    stderr.writeLine(error.msg)
    quit(1)
