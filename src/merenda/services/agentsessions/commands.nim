## Extract tool details while the worker has the corresponding JSON record.
import std/[json, strutils]
import ./types

const CommandPreviewBytes = 96

func shellCommand(item: JsonNode): string =
  let command = item{"command"}
  if command.isNil:
    return
  if command.kind == JString:
    return command.getStr()
  if command.kind != JArray:
    return
  if command.len == 3 and command[1].getStr() in ["-c", "-lc", "-ic", "-ilc"]:
    return command[2].getStr()
  for arg in command:
    if result.len > 0:
      result.add ' '
    result.add arg.getStr()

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
  var label = name
  for key in ["command", "file_path", "pattern", "query", "url", "description"]:
    let value = input{key}.getStr().preview()
    if value.len > 0:
      label = (if key == "command": value else: name & " " & value)
      break
  result = ChatCommand(
    id: id, summary: label, shell: name in ["Bash", "PowerShell"], status: "Running"
  )
  let command = input{"command"}.getStr()
  result.input = (if command.len > 0: command else: input.pretty())

proc codexCommand*(item: JsonNode): ChatCommand =
  let kind = item{"type"}.getStr()
  let command = item.shellCommand()
  var label = command.preview()
  if kind in ["McpToolCall", "mcp_tool_call"]:
    label = item{"server"}.getStr() & " / " & item{"tool"}.getStr()
  if label.len == 0:
    label = "Command"
  result = ChatCommand(
    id: item{"id"}.getStr(item{"call_id"}.getStr()),
    summary: label,
    shell: kind notin ["McpToolCall", "mcp_tool_call"],
  )
  if kind in ["McpToolCall", "mcp_tool_call"]:
    let args = item{"arguments"}
    if not args.isNil:
      result.input = args.pretty()
    var output = item{"result", "content"}.toolOutput()
    if output.len == 0:
      output = item{"error"}.getStr(item{"error", "message"}.getStr())
    result.output = move output
  else:
    result.input = command
    let aggregated = item{"aggregated_output"}.getStr()
    result.output = (
      if aggregated.len > 0: aggregated
      else: item{"stdout"}.getStr() & item{"stderr"}.getStr()
    )
  let code = item{"exit_code"}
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
