## Extract tool details while the worker has the corresponding JSON record.
import std/[json, os, parseutils, strutils]
import ./types

const CommandPreviewBytes = 96

const
  Shells = ["sh", "bash", "zsh", "dash", "ksh", "fish", "ash"]
  ShellSpaces = {' ', '\t'}

func scriptIndex(args: openArray[string]): int =
  ## A shell's -c takes one script argument. Keep invocations that pass
  ## positional parameters intact, and never strip e.g. python -c.
  if args.len < 3:
    return -1
  let shell = ord(args[0] in ["env", "/usr/bin/env"])
  if args[shell].lastPathPart() notin Shells:
    return -1
  for i in shell + 1 ..< args.high:
    let flag = args[i]
    if flag in ["--login", "--noprofile", "--norc"]:
      continue
    if flag.len < 2 or flag[0] != '-' or not flag[1 ..^ 1].allCharsInSet(
      {'i', 'l', 'c'}
    ):
      return -1
    if 'c' in flag:
      return (if i + 1 == args.high: args.high else: -1)
  -1

func unwrapped(script: string): string =
  ## Live clients may serialize argv as a command line. Read a complete
  ## wrapper only, including adjacent quotes used to encode apostrophes.
  ## No evaluation or expansion is performed.
  result = script
  var i = script.skipWhile(ShellSpaces)
  let first = script.substr(i, i + script.skipUntil(Whitespace, i) - 1)
  if first.strip(chars = {'\'', '"'}).lastPathPart() notin Shells and
      first notin ["env", "/usr/bin/env"]:
    return
  var args: seq[string]
  while i < script.len:
    var quote: char
    var word: string
    while i < script.len:
      let ch = script[i]
      if quote == '\0' and ch in ShellSpaces:
        break
      if quote == '\0' and ch in {';', '&', '|', '>', '<', '\n', '\r'}:
        return
      if ch in {'\'', '"'} and quote == '\0':
        quote = ch
      elif ch == quote:
        quote = '\0'
      elif ch == '\\' and quote != '\'':
        if i + 1 >= script.len:
          return
        if quote == '\0' or script[i + 1] in {'"', '\\', '$', '`'}:
          inc i
        word.add script[i]
      else:
        word.add ch
      inc i
    if quote != '\0':
      return
    args.add move word
    i += script.skipWhile(ShellSpaces, i)
  let index = args.scriptIndex()
  if index >= 0:
    result = args[index]

func shellCommand(item: JsonNode, scriptOnly = false): string =
  let command = item{"command"}
  if command.isNil:
    return
  if command.kind == JString:
    return command.getStr().unwrapped()
  if command.kind != JArray:
    return
  var args: seq[string]
  for arg in command:
    args.add arg.getStr()
  let index = args.scriptIndex()
  if index >= 0:
    return args[index].unwrapped()
  if not scriptOnly:
    return args.join(" ")

func leadingDirectoryChange*(item: JsonNode): string =
  ## Read a literal leading cd from a shell invocation. Never interpret
  ## substitutions, command output, or arbitrary arguments as directories.
  const
    spaces = {' ', '\t'}
    separators = {';', '&', '|', '\n', '\r'}
  let script = item.shellCommand(scriptOnly = true)
  var i = script.skipWhile(spaces)
  if script.skip("cd", i) == 0 or script.skipWhile(spaces, i + 2) == 0:
    return
  i += 2
  i += script.skipWhile(spaces, i)
  if script.skip("--", i) > 0 and script.skipWhile(spaces, i + 2) > 0:
    i += 2
    i += script.skipWhile(spaces, i)
  if i >= script.len:
    return
  if script[i] in {'"', '\''}:
    let stop = script.find(script[i], i + 1)
    if stop < 0 or script[i + 1] == '~':
      return
    result = script.substr(i + 1, stop - 1)
    i = stop + 1
  else:
    let length = script.skipUntil(Whitespace + separators, i)
    result = script.substr(i, i + length - 1)
    i += length
  i += script.skipWhile(spaces, i)
  if (i < script.len and script[i] notin separators) or
      result.find({'$', '`', '\0', '\n', '\r', '*', '?'}) >= 0:
    result.setLen(0)

func preview(text: string): string =
  result = text.truncated(CommandPreviewBytes).splitWhitespace().join(" ")

proc toolOutput*(node: JsonNode): string =
  if node.isNil:
    return
  case node.kind
  of JString:
    result = node.getStr()
  of JArray:
    for part in node:
      if part{"type"}.getStr() == "text":
        if result.len > 0:
          result.add "\n"
        result.add part{"text"}.getStr()
  else:
    discard

proc claudeCommand*(id, name: string, input: JsonNode): ChatCommand =
  let shell = name in ["Bash", "PowerShell"]
  let command = (if shell: input.shellCommand() else: input{"command"}.getStr())
  var label = name
  for key in ["command", "file_path", "pattern", "query", "url", "description"]:
    let value = (if key == "command": command else: input{key}.getStr()).preview()
    if value.len > 0:
      label = (if key == "command": value else: name & " " & value)
      break
  result = ChatCommand(id: id, summary: label, shell: shell, status: "Running")
  result.input = (if command.len > 0: command else: input.pretty())

proc codexCommand*(item: JsonNode): ChatCommand =
  let kind = item{"type"}.getStr()
  let command = item.shellCommand()
  var label = command.preview()
  if kind in ["McpToolCall", "mcp_tool_call", "mcpToolCall"]:
    label = item{"server"}.getStr() & " / " & item{"tool"}.getStr()
  if label.len == 0:
    label = "Command"
  result = ChatCommand(
    id: item{"id"}.getStr(item{"call_id"}.getStr()),
    summary: label,
    shell: kind notin ["McpToolCall", "mcp_tool_call", "mcpToolCall"],
  )
  if kind in ["McpToolCall", "mcp_tool_call", "mcpToolCall"]:
    let args = item{"arguments"}
    if not args.isNil:
      result.input = args.pretty()
    var output = item{"result", "content"}.toolOutput()
    if output.len == 0:
      output = item{"error"}.getStr(item{"error", "message"}.getStr())
    result.output = move output
  else:
    result.input = command
    let aggregated = item{"aggregated_output"}.getStr(item{"aggregatedOutput"}.getStr())
    result.output = (
      if aggregated.len > 0: aggregated
      else: item{"stdout"}.getStr() & item{"stderr"}.getStr()
    )
  let code = (if item.hasKey("exit_code"): item{"exit_code"}
  else: item{"exitCode"})
  if kind == "exec_command_begin" or
      item{"status"}.getStr() in ["in_progress", "inProgress"]:
    result.status = "Running"
  elif code != nil and code.kind == JInt and code.getInt() != 0:
    result.status = "Exit " & $code.getInt()
  elif item{"status"}.getStr() in ["failed", "declined", "cancelled"] or
      item{"result", "isError"}.getBool():
    result.status = "Failed"
  else:
    result.status = "Done"

proc claudeResult*(part: JsonNode): ChatCommand =
  result.id = part{"tool_use_id"}.getStr()
  result.status = (if part{"is_error"}.getBool(): "Failed" else: "Done")
  result.output = part{"content"}.toolOutput()
