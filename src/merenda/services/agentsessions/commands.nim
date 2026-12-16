## Short tool summaries for the timeline and on-demand details for the open row.
import std/[json, strutils]
import ./types

const
  CommandPreviewBytes = 96
  CommandDetailBytes = 24 * 1024

type CommandDetails* = object
  input*, output*: string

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

func claudeCommand*(id, name: string, input: JsonNode, offset: int64): ChatCommand =
  var label = name
  for key in ["command", "file_path", "pattern", "query", "url", "description"]:
    let value = input{key}.getStr().preview()
    if value.len > 0:
      label = (if key == "command": value else: name & " " & value)
      break
  ChatCommand(
    id: id,
    summary: label,
    shell: name in ["Bash", "PowerShell"],
    status: "Running",
    inputOffset: offset,
    resultOffset: -1,
  )

func codexCommand*(item: JsonNode, offset: int64): ChatCommand =
  let kind = item{"type"}.getStr()
  var label = item.shellCommand().preview()
  if kind == "McpToolCall":
    label = item{"server"}.getStr() & " / " & item{"tool"}.getStr()
  if label.len == 0:
    label = "Command"
  result = ChatCommand(
    id: item{"id"}.getStr(item{"call_id"}.getStr()),
    summary: label,
    shell: kind != "McpToolCall",
    inputOffset: offset,
    resultOffset: offset,
  )
  let code = item{"exit_code"}
  if kind == "exec_command_begin" or
      item{"status"}.getStr() in ["in_progress", "inProgress"]:
    result.status = "Running"
    result.resultOffset = -1
  elif code != nil and code.kind == JInt and code.getInt() != 0:
    result.status = "Exit " & $code.getInt()
  elif item{"status"}.getStr() in ["failed", "declined", "cancelled"] or
      item{"result", "isError"}.getBool():
    result.status = "Failed"
  else:
    result.status = "Done"

proc recordAt(file: File, offset: int64): JsonNode =
  file.setFilePos(offset)
  parseJson(file.readLine())

proc toolOutput(node: JsonNode): string =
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

proc claudePart(file: File, offset: int64, id, key: string): JsonNode =
  let record = file.recordAt(offset)
  for part in record{"message", "content"}.arrayItems():
    if part{key}.getStr() == id:
      return part
  raise newException(IOError, "The transcript changed. Refresh this chat.")

proc codexPart(file: File, offset: int64, id: string): JsonNode =
  let data = file.recordAt(offset){"payload"}
  result = (if data{"type"}.getStr() == "item_completed": data{"item"}
  else: data)
  if result.isNil or result{"id"}.getStr(result{"call_id"}.getStr()) != id:
    raise newException(IOError, "The transcript changed. Refresh this chat.")

proc readCommandDetails*(
    provider: AgentProvider, path: string, command: ChatCommand
): CommandDetails =
  ## The path and offsets come from the selected transcript, never a link target.
  try:
    if not path.isRegularFile():
      raise newException(IOError, "Transcript unavailable.")
    let file = open(path)
    defer:
      file.close()
    case provider
    of apClaude:
      let input = file.claudePart(command.inputOffset, command.id, "id"){"input"}
      result.input = input{"command"}.getStr()
      if result.input.len == 0 and not input.isNil:
        result.input = input.pretty()
      if command.resultOffset >= 0:
        result.output = file.claudePart(command.resultOffset, command.id, "tool_use_id"){
          "content"
        }.toolOutput()
    of apCodex:
      let item = file.codexPart(command.inputOffset, command.id)
      let response = (
        if command.resultOffset > command.inputOffset:
          file.codexPart(command.resultOffset, command.id)
        else:
          item
      )
      if item{"type"}.getStr() == "McpToolCall":
        let args = item{"arguments"}
        if not args.isNil:
          result.input = args.pretty()
        result.output = response{"result", "content"}.toolOutput()
        if result.output.len == 0:
          result.output =
            response{"error"}.getStr(response{"error", "message"}.getStr())
      else:
        result.input = item.shellCommand()
        result.output = response{"aggregated_output"}.getStr()
        if result.output.len == 0:
          result.output = response{"stdout"}.getStr() & response{"stderr"}.getStr()
    if result.output.len == 0:
      result.output = (
        if command.resultOffset < 0: "Waiting for a result…"
        else: "No output recorded."
      )
    result.input = result.input.truncated(CommandDetailBytes)
    if result.output.len > CommandDetailBytes:
      result.output =
        result.output.truncated(CommandDetailBytes) & "\n[Output truncated]"
  except CatchableError as error:
    result.output = "Could not read the command. " & error.msg
