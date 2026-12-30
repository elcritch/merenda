## Model Context Protocol (MCP) tools over the development-control client.
##
## `McpServer` turns MCP JSON-RPC messages into `DevRequest` calls on a running
## app's control socket. It owns no GUI state and performs no I/O on stdin or
## stdout; `tools/merenda_mcp.nim` provides the stdio transport.
import std/[base64, json, os, strutils]
import ./[protocol, transport]

when defined(posix):
  import std/posix

const
  McpProtocolVersions* = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]
    ## Supported MCP revisions, newest first.
  McpServerName* = "merenda-dev"
  McpServerVersion* = "0.1.0"
  McpParseError = -32700
  McpInvalidRequest = -32600
  McpMethodNotFound = -32601
  McpInvalidParams = -32602

  McpInstructions =
    """Controls a Merenda app with app.startDevControl() or an instrumented build
started with MERENDA_DEV_CONTROL=1 (or MERENDA_DEV_SOCKET=/abs/path).
Pick a target with `pid` or `socket` on each call unless the server was started
with a default; merenda_apps lists apps on the default per-user sockets.
Call merenda_windows for window IDs. merenda_accessibility lists a window's
controls with labels, actions and frames; prefer merenda_accessibility_action
or a click at a frame's center over guessing positions from a screenshot.
Use merenda_screenshot to check what the window shows.
Coordinates are logical content points with a top-left origin; screenshots are
in backing pixels, so divide pixel positions by the reported scale.
Input is delivered once and never retried: a timeout may mean it was already
delivered, so take a screenshot before repeating an input command."""

type
  DevSender* =
    proc(path: string, request: DevRequest, timeoutMs: int): JsonNode {.closure.}
    ## Sends one request and returns its `responseJson` envelope.

  McpServer* = ref object
    socketPath*: string ## Default target when a call names no `pid` or `socket`.
    timeoutMs*: int ## Overall deadline for each development-control request.
    send*: DevSender
    nextRequest: uint64

  McpToolError = object of CatchableError

proc newMcpServer*(
    socketPath = "", timeoutMs = 15000, send: DevSender = nil
): McpServer =
  ## Creates an adapter. `send` defaults to `sendDevRequest`; tests can replace it.
  result = McpServer(socketPath: socketPath, timeoutMs: timeoutMs, send: send)
  if result.send.isNil:
    result.send = proc(path: string, request: DevRequest, timeoutMs: int): JsonNode =
      sendDevRequest(path, request, timeoutMs)

proc toolError(message: string) {.noreturn.} =
  raise newException(McpToolError, message)

proc targetSchema(): JsonNode =
  %*{
    "pid": {
      "type": "integer",
      "minimum": 1,
      "description":
        "Process ID of the app; uses its default socket /tmp/merenda-dev-<uid>/<pid>.sock",
    },
    "socket": {
      "type": "string",
      "description": "Absolute socket path, for apps started with MERENDA_DEV_SOCKET",
    },
  }

proc windowSchema(): JsonNode =
  %*{"type": "string", "description": "Window ID from merenda_windows, such as w1"}

proc modifiersSchema(): JsonNode =
  %*{
    "type": "array",
    "items": {"type": "string", "enum": ["shift", "control", "option", "command"]},
    "description": "Modifier keys held during the event",
  }

proc tool(
    name, title, description: string,
    properties: JsonNode = newJObject(),
    required: openArray[string] = [],
    readOnly = false,
    targeted = true,
): JsonNode =
  var schemaProperties =
    if targeted:
      targetSchema()
    else:
      newJObject()
  for key, value in properties:
    schemaProperties[key] = value
  var schema = %*{"type": "object", "properties": schemaProperties}
  if required.len > 0:
    schema["required"] = %required
  result =
    %*{"name": name, "title": title, "description": description, "inputSchema": schema}
  if readOnly:
    result["annotations"] = %*{"readOnlyHint": true, "openWorldHint": false}

proc mcpTools*(): JsonNode =
  ## Tool descriptors returned by `tools/list`.
  result = newJArray()
  result.add tool(
    "merenda_apps",
    "List Merenda apps",
    "Lists apps listening on the default per-user development-control sockets. " &
      "Apps started with MERENDA_DEV_SOCKET are not listed. `running` is false " &
      "for sockets left behind by a process that exited abnormally.",
    readOnly = true,
    targeted = false,
  )
  result.add tool(
    "merenda_info",
    "App info",
    "Reports the app PID, protocol version and capabilities.",
    readOnly = true,
  )
  result.add tool(
    "merenda_windows",
    "List windows",
    "Lists windows and popup hosts with IDs, titles, logical sizes, content " &
      "scale, visibility, readiness, key-window state and modal blocking. IDs " &
      "last for one app run and are never reused.",
    readOnly = true,
  )
  result.add tool(
    "merenda_screenshot",
    "Capture window",
    "Renders a fresh frame of a window's client area and returns it as a PNG " &
      "image at backing-pixel resolution. Excludes native titlebars and OS " &
      "effects. With `output`, writes the PNG to that path instead of " &
      "returning the image.",
    %*{
      "window": windowSchema(),
      "output": {
        "type": "string",
        "description": "Optional file path for the PNG, written by this MCP server",
      },
    },
    ["window"],
  )
  result.add tool(
    "merenda_pointer",
    "Pointer event",
    "Sends a pointer event at logical content coordinates through normal " &
      "NimKit dispatch. `click` sends down then up. For a drag, send `down`, " &
      "one or more `drag` events, then `up`. `scroll` uses deltaX and deltaY. " &
      "The result reports whether a responder handled the event.",
    %*{
      "window": windowSchema(),
      "action":
        {"type": "string", "enum": ["move", "down", "up", "drag", "click", "scroll"]},
      "x": {"type": "number", "description": "Logical x from the content's left edge"},
      "y": {"type": "number", "description": "Logical y from the content's top edge"},
      "button": {"type": "string", "enum": ["primary", "secondary", "other"]},
      "deltaX": {"type": "number", "description": "Horizontal scroll delta"},
      "deltaY": {"type": "number", "description": "Vertical scroll delta"},
      "modifiers": modifiersSchema(),
    },
    ["window", "action", "x", "y"],
  )
  result.add tool(
    "merenda_key",
    "Key event",
    "Sends a key event to the window's responder chain. Key names are NimKit " &
      "key names without the `key` prefix, such as a, enter, tab, arrowleft, " &
      "backspace or escape. `press` sends down then up. Use merenda_text to " &
      "type text.",
    %*{
      "window": windowSchema(),
      "key": {"type": "string", "description": "Key name, case-insensitive"},
      "action": {"type": "string", "enum": ["press", "down", "up"], "default": "press"},
      "modifiers": modifiersSchema(),
    },
    ["window", "key"],
  )
  result.add tool(
    "merenda_text",
    "Insert text",
    "Commits UTF-8 text to the window's focused responder, as if typed. " &
      "Does not simulate IME composition.",
    %*{"window": windowSchema(), "text": {"type": "string"}},
    ["window", "text"],
  )
  result.add tool(
    "merenda_theme_load",
    "Load CSS theme",
    "Reads a CSS file on the app's host and applies it to the app appearance. " &
      "Each load starts from the appearance saved before the first load. CSS " &
      "errors leave the current appearance unchanged.",
    %*{
      "file": {
        "type": "string",
        "description": "CSS file path; relative paths resolve in this MCP server",
      }
    },
    ["file"],
  )
  result.add tool(
    "merenda_theme_reload", "Reload CSS theme",
    "Rereads the last CSS file loaded with merenda_theme_load.",
  )
  result.add tool(
    "merenda_accessibility",
    "Accessibility tree",
    "Lists a window's accessibility elements: role, label, value, traits, " &
      "actions and frame. Frames are [x, y, width, height] in the same logical " &
      "coordinates as merenda_pointer, so a frame's center can be clicked. " &
      "Element IDs such as e3 stay stable while the element remains in the " &
      "window. The default outline shows one element per line; `json` returns " &
      "the raw tree. Pass `element` to list only that element's subtree. Large " &
      "trees stop at 2000 elements and report `truncated`.",
    %*{
      "window": windowSchema(),
      "element":
        {"type": "string", "description": "Optional element ID whose subtree to list"},
      "format": {"type": "string", "enum": ["outline", "json"], "default": "outline"},
    },
    ["window"],
    readOnly = true,
  )
  result.add tool(
    "merenda_accessibility_action",
    "Perform accessibility action",
    "Performs one of an element's accessibility actions, such as press on a " &
      "button, increment or decrement on a stepper or slider, showMenu on a " &
      "popup or combo box, or expand and collapse on a disclosure row. Use " &
      "merenda_accessibility to find element IDs and their actions. Returns " &
      "whether the control performed the action.",
    %*{
      "window": windowSchema(),
      "element": {"type": "string", "description": "Element ID, such as e3"},
      "action": {"type": "string", "description": "Action name listed for the element"},
    },
    ["window", "element", "action"],
  )

proc listDevApps*(): JsonNode =
  ## Sockets named `<pid>.sock` in this user's default directory, with liveness.
  result = newJArray()
  when defined(posix):
    let directory = devSocketPath(1).parentDir()
    if not dirExists(directory):
      return
    for kind, path in walkDir(directory):
      let (_, name, extension) = path.splitFile()
      if extension != ".sock" or name.len == 0 or not name.allCharsInSet(Digits):
        continue
      var pid: int
      try:
        pid = parseInt(name)
      except ValueError:
        continue
      if pid <= 0:
        continue
      let running = posix.kill(Pid(pid), 0) == 0 or errno == EPERM
      result.add %*{"pid": pid, "socket": path, "running": running}

proc targetPath(server: McpServer, arguments: JsonNode): string =
  let hasPid = arguments.hasKey("pid")
  let hasSocket = arguments.hasKey("socket")
  if hasPid and hasSocket:
    toolError("Pass either pid or socket, not both")
  if hasPid:
    let pid = arguments["pid"]
    if pid.kind != JInt or pid.getBiggestInt() <= 0 or pid.getBiggestInt() > int32.high:
      toolError("pid must be a positive integer")
    return devSocketPath(pid.getInt().Positive)
  if hasSocket:
    if arguments["socket"].kind != JString or arguments["socket"].getStr().len == 0:
      toolError("socket must be a non-empty string")
    return arguments["socket"].getStr()
  if server.socketPath.len == 0:
    toolError(
      "No target app. Pass pid or socket, or start the MCP server with " &
        "--pid or --socket. merenda_apps lists running apps."
    )
  server.socketPath

proc devRequest(server: McpServer, command: string, arguments: JsonNode): DevRequest =
  ## Reuses the wire validation the app applies before dispatch.
  var wire = newJObject()
  for key, value in arguments:
    if key notin ["pid", "socket", "output", "format", "id", "command"]:
      wire[key] = value
  inc server.nextRequest
  wire["id"] = %("mcp-" & $server.nextRequest)
  wire["command"] = %command
  try:
    parseDevRequest($wire)
  except DevProtocolError as error:
    toolError(error.msg)

proc textContent(text: string): JsonNode =
  %*{"type": "text", "text": text}

proc toolResult(content: JsonNode, isError = false): JsonNode =
  result = %*{"content": content}
  if isError:
    result["isError"] = %true

proc textResult(text: string, isError = false): JsonNode =
  toolResult(%[textContent(text)], isError)

proc failureResult(response: JsonNode): JsonNode =
  let error = response{"error"}
  if error.isNil or error.kind != JObject:
    return textResult("Request failed: " & $response, true)
  textResult(error{"code"}.getStr() & ": " & error{"message"}.getStr(), true)

proc sendRequest(server: McpServer, path: string, request: DevRequest): JsonNode =
  result = server.send(path, request, server.timeoutMs)
  if result.isNil or result.kind != JObject or not result.hasKey("ok"):
    raise newException(IOError, "Invalid development-control response")

proc addOutline(text: var string, element: JsonNode, depth: int) =
  text.add repeat("  ", depth)
  text.add "- " & element{"id"}.getStr() & " " & element{"role"}.getStr()
  for (key, prefix) in [("label", " "), ("value", " value="), ("help", " help=")]:
    if element.hasKey(key):
      text.add prefix & $element[key] # JSON quoting escapes newlines.
  if element.hasKey("identifier"):
    text.add " #" & element["identifier"].getStr()
  if element.hasKey("actions"):
    var names: seq[string]
    for action in element["actions"]:
      names.add action.getStr()
    text.add " [" & names.join(",") & "]"
  if element.hasKey("traits"):
    var names: seq[string]
    for trait in element["traits"]:
      names.add trait.getStr()
    text.add " {" & names.join(",") & "}"
  let frame = element{"frame"}
  if not frame.isNil and frame.len == 4:
    proc number(node: JsonNode): string =
      let value = node.getFloat()
      if value == value.int.float:
        $value.int
      else:
        $value

    text.add " @" & frame[0].number() & "," & frame[1].number() & " " & frame[2].number() &
      "x" & frame[3].number()
  text.add "\n"
  if element.hasKey("children"):
    for child in element["children"]:
      text.addOutline(child, depth + 1)

proc accessibilityOutline*(tree: JsonNode): string =
  ## One line per element: `- id role "label" value=".." #identifier [actions]
  ## {traits} @x,y widthxheight`, indented by depth.
  result = "window " & tree{"window"}.getStr()
  if tree{"truncated"}.getBool():
    result.add " (truncated at 2000 elements)"
  result.add "\n"
  for element in tree{"elements"}:
    result.addOutline(element, 0)

proc callDevTool(
    server: McpServer, command: string, arguments: JsonNode, press = false
): JsonNode =
  let path = server.targetPath(arguments)
  var request = server.devRequest(command, arguments)
  if press:
    # Two separate deliveries; a failed `down` is reported without sending `up`.
    let down = server.sendRequest(path, request)
    if not down["ok"].getBool():
      return failureResult(down)
    request.action = "up"
    let up = server.sendRequest(path, request)
    if not up["ok"].getBool():
      return failureResult(up)
    let handled =
      down["result"]{"handled"}.getBool() or up["result"]{"handled"}.getBool()
    return textResult($(%*{"handled": handled}))
  let response = server.sendRequest(path, request)
  if not response["ok"].getBool():
    return failureResult(response)
  var payload = response["result"]
  if request.command == dcAccessibility and arguments{"format"}.getStr() != "json":
    return textResult(payload.accessibilityOutline())
  if request.command != dcScreenshot:
    return textResult($payload)
  let data = payload{"data"}.getStr()
  payload = payload.copy()
  payload.delete("data")
  let output = arguments{"output"}.getStr()
  if output.len > 0:
    let file = absolutePath(output)
    writeFile(file, decode(data))
    payload["output"] = %file
    return textResult($payload)
  toolResult(
    %[%*{"type": "image", "data": data, "mimeType": "image/png"}, textContent($payload)]
  )

const DevToolCommands = [
  ("merenda_info", "info"),
  ("merenda_windows", "windows"),
  ("merenda_screenshot", "screenshot"),
  ("merenda_pointer", "pointer"),
  ("merenda_key", "key"),
  ("merenda_text", "text"),
  ("merenda_theme_load", "theme-load"),
  ("merenda_theme_reload", "theme-reload"),
  ("merenda_accessibility", "accessibility"),
  ("merenda_accessibility_action", "accessibility-action"),
]

proc isTool(name: string): bool =
  if name == "merenda_apps":
    return true
  for (tool, _) in DevToolCommands:
    if tool == name:
      return true

proc callTool(server: McpServer, name: string, arguments: JsonNode): JsonNode =
  ## Tool failures are results with `isError`, so the model can read and react.
  try:
    if name == "merenda_apps":
      return textResult($(%*{"apps": listDevApps()}))
    var command: string
    for (tool, wireName) in DevToolCommands:
      if tool == name:
        command = wireName
    var forwarded = arguments
    var press = false
    if command == "key":
      let action = arguments{"action"}
      press = action.isNil or (action.kind == JString and action.getStr() == "press")
      if press:
        forwarded = arguments.copy()
        forwarded["action"] = %"down"
    elif command == "theme-load" and arguments{"file"}.kind == JString:
      # The app requires absolute paths; resolve against this server's directory.
      forwarded = arguments.copy()
      forwarded["file"] = %absolutePath(arguments["file"].getStr())
    server.callDevTool(command, forwarded, press)
  except McpToolError, ValueError, IOError, OSError:
    textResult(getCurrentExceptionMsg(), true)

proc rpcResult(id, payload: JsonNode): JsonNode =
  %*{"jsonrpc": "2.0", "id": id, "result": payload}

proc rpcError(id: JsonNode, code: int, message: string): JsonNode =
  %*{"jsonrpc": "2.0", "id": id, "error": {"code": code, "message": message}}

proc initializeResult(params: JsonNode): JsonNode =
  var version = McpProtocolVersions[0]
  let requested = params{"protocolVersion"}
  if not requested.isNil and requested.kind == JString and
      requested.getStr() in McpProtocolVersions:
    version = requested.getStr()
  %*{
    "protocolVersion": version,
    "capabilities": {"tools": {"listChanged": false}},
    "serverInfo": {
      "name": McpServerName,
      "title": "Merenda development control",
      "version": McpServerVersion,
    },
    "instructions": McpInstructions,
  }

proc handleMcpRequest*(server: McpServer, message: JsonNode): JsonNode =
  ## Handles one decoded JSON-RPC message. Returns nil for notifications.
  if message.kind != JObject or message{"jsonrpc"}.getStr() != "2.0" or
      message{"method"}.isNil or message["method"].kind != JString:
    let id =
      if message.kind == JObject:
        message{"id"}
      else:
        nil
    return rpcError(
      if id.isNil:
        newJNull()
      else:
        id,
      McpInvalidRequest,
      "Invalid JSON-RPC request",
    )
  if not message.hasKey("id"):
    return nil # Notifications, including initialized and cancelled, need no reply.
  let id = message["id"]
  if id.kind notin {JString, JInt}:
    return
      rpcError(newJNull(), McpInvalidRequest, "Request id must be a string or integer")
  let params = message{"params"}
  if not params.isNil and params.kind != JObject:
    return rpcError(id, McpInvalidParams, "params must be an object")
  case message["method"].getStr()
  of "initialize":
    rpcResult(
      id,
      initializeResult(
        if params.isNil:
          newJObject()
        else:
          params
      ),
    )
  of "ping":
    rpcResult(id, newJObject())
  of "tools/list":
    rpcResult(id, %*{"tools": mcpTools()})
  of "tools/call":
    let name =
      if params.isNil:
        ""
      else:
        params{"name"}.getStr()
    if not name.isTool():
      return rpcError(id, McpInvalidParams, "Unknown tool: " & name)
    var arguments = params{"arguments"}
    if arguments.isNil or arguments.kind == JNull:
      arguments = newJObject()
    if arguments.kind != JObject:
      return rpcError(id, McpInvalidParams, "Tool arguments must be an object")
    rpcResult(id, server.callTool(name, arguments))
  else:
    rpcError(id, McpMethodNotFound, "Method not found: " & message["method"].getStr())

proc handleMcpMessage*(server: McpServer, line: string): string =
  ## Handles one newline-delimited stdio message. Returns "" when no reply is due.
  var message: JsonNode
  try:
    message = parseJson(line)
  except JsonParsingError, ValueError:
    return $rpcError(newJNull(), McpParseError, "Parse error")
  let reply = server.handleMcpRequest(message)
  if not reply.isNil:
    result = $reply
