import std/[base64, json, options, os, strutils, unittest]
import sigils/selectors
import sigils/rpcs/jsonrpc
import merenda/nimkit/devcontrol/[mcp, protocol, transport]

suite "Development control protocol":
  test "typed requests round trip with stable wire names":
    let request = DevRequest(
      id: "input-1",
      command: dcPointer,
      window: "w2",
      action: "click",
      x: 12.5,
      y: 20,
      modifiers: @["shift"],
    )
    let parsed = parseDevRequest($request.requestJson())
    check parsed.id == request.id
    check parsed.command == dcPointer
    check parsed.x == 12.5
    check parsed.modifiers == @["shift"]
    check request.requestJson()["command"].getStr() == "pointer"

  test "invalid types and unsupported commands fail before GUI dispatch":
    for input in [
      "[]", "null", "{", "{\"version\":true}", "{\"command\":true}",
      "{\"command\":\"text\",\"window\":\"w1\",\"text\":3}",
      "{\"command\":\"pointer\",\"window\":\"w1\",\"action\":\"click\",\"x\":1e100,\"y\":0}",
    ]:
      expect DevProtocolError:
        discard parseDevRequest(input)
    try:
      discard parseDevRequest("{\"version\":1,\"command\":\"quit\"}")
      check false
    except DevProtocolError as error:
      check error.code == "unknown_command"

  test "Sigils JSON RPC routes typed requests and validates parameters":
    let endpoint = DynamicAgent()
    proc invoke(self: DynamicAgent, request: DevRequest): JsonNode =
      request.requestJson()

    discard endpoint.addMethod(DevRequestSelector, toDynamicMethod(invoke))
    let adapter = newJsonRpcAdapter()
    adapter.registerSelector("merenda", endpoint, DevRequestSelector)
    let request = DevRequest(id: "rpc-1", command: dcInfo)
    let reply = parseJson(adapter.handleJsonRpc($request.rpcRequestJson()).get())
    check reply["jsonrpc"].getStr() == "2.0"
    check reply["id"].getStr() == "rpc-1"
    check reply["result"]["command"].getStr() == "info"
    let invalid = parseJson(
      adapter
        .handleJsonRpc(
          """{"jsonrpc":"2.0","id":7,"method":"merenda.request","params":{"command":"text","window":"w1","text":3}}"""
        )
        .get()
    )
    check invalid["error"]["code"].getInt() == RpcInvalidParams
    let missing = parseJson(
      adapter
        .handleJsonRpc("""{"jsonrpc":"2.0","id":8,"method":"merenda.missing"}""")
        .get()
    )
    check missing["error"]["code"].getInt() == RpcMethodNotFound

  test "errors and successful unhandled events have distinct representations":
    let failure = devFailure("r1", "window_not_found", "Closed").responseJson()
    check not failure["ok"].getBool()
    check failure["id"].getStr() == "r1"
    check failure["error"]["code"].getStr() == "window_not_found"
    let success = devSuccess("r2", %*{"handled": false}).responseJson()
    check success["ok"].getBool()
    check not success["result"]["handled"].getBool()

suite "Development control MCP adapter":
  proc call(server: McpServer, name: string, arguments: JsonNode): JsonNode =
    let reply = server.handleMcpMessage(
      $(
        %*{
          "jsonrpc": "2.0",
          "id": 1,
          "method": "tools/call",
          "params": {"name": name, "arguments": arguments},
        }
      )
    )
    parseJson(reply)

  test "lifecycle negotiates a version and never answers notifications":
    let server = newMcpServer()
    let reply = parseJson(
      server.handleMcpMessage(
        """{"jsonrpc":"2.0","id":"i","method":"initialize","params":{"protocolVersion":"2024-11-05"}}"""
      )
    )
    check reply["result"]["protocolVersion"].getStr() == "2024-11-05"
    check reply["result"]["capabilities"].hasKey("tools")
    let future = parseJson(
      server.handleMcpMessage(
        """{"jsonrpc":"2.0","id":2,"method":"initialize","params":{"protocolVersion":"2099-01-01"}}"""
      )
    )
    check future["result"]["protocolVersion"].getStr() == McpProtocolVersions[0]
    check server.handleMcpMessage(
      """{"jsonrpc":"2.0","method":"notifications/initialized"}"""
    ).len == 0
    check parseJson(server.handleMcpMessage("{"))["error"]["code"].getInt() == -32700
    let unknown = server.call("merenda_missing", newJObject())
    check unknown["error"]["code"].getInt() == RpcInvalidParams

  test "tool calls validate locally and send each input once to their target":
    var sent: seq[(string, DevRequest)]
    var reply = %*{"version": 1, "id": "", "ok": true, "result": {"handled": true}}
    let server = newMcpServer(
      "/tmp/default.sock",
      send = proc(path: string, request: DevRequest, timeoutMs: int): JsonNode =
        sent.add (path, request)
        reply,
    )
    let clickArguments = %*{"window": "w1", "action": "click", "x": 12.5, "y": 8}
    # A PID only maps to a socket path on Unix.
    when defined(posix):
      let target = devSocketPath(4242)
      clickArguments["pid"] = %4242
    else:
      let target = "/tmp/other.sock"
      clickArguments["socket"] = %target
    let click = server.call("merenda_pointer", clickArguments)
    check not click["result"].hasKey("isError")
    require sent.len == 1
    check sent[0][0] == target
    check sent[0][1].command == dcPointer
    check sent[0][1].x == 12.5

    for arguments in [
      %*{"window": "w1", "action": "fly", "x": 0, "y": 0},
      %*{
        "pid": 1,
        "socket": "/tmp/x.sock",
        "window": "w1",
        "action": "move",
        "x": 0,
        "y": 0,
      },
    ]:
      check server.call("merenda_pointer", arguments)["result"]["isError"].getBool()
    check sent.len == 1

    discard server.call("merenda_key", %*{"window": "w2", "key": "enter"})
    require sent.len == 3
    check sent[1][0] == "/tmp/default.sock"
    check sent[1][1].action == "down"
    check sent[2][1].action == "up"

    reply = %*{
      "version": 1,
      "id": "",
      "ok": false,
      "error": {"code": "window_not_found", "message": "Window is unavailable: w9"},
    }
    let failed = server.call("merenda_text", %*{"window": "w9", "text": "hi"})
    check failed["result"]["isError"].getBool()
    check failed["result"]["content"][0]["text"].getStr().startsWith("window_not_found")

  test "accessibility trees render as an indented outline":
    let tree = %*{
      "window": "w1",
      "elements": [
        {
          "id": "e1",
          "role": "group",
          "frame": [0, 0, 320, 240],
          "children": [
            {
              "id": "e2",
              "role": "button",
              "label": "Save \"all\"",
              "traits": ["button", "disabled"],
              "actions": ["press"],
              "frame": [20.5, 80, 100, 30],
            }
          ],
        }
      ],
    }
    check tree.accessibilityOutline() ==
      "window w1\n- e1 group @0,0 320x240\n" &
      "  - e2 button \"Save \\\"all\\\"\" [press] {button,disabled} @20.5,80 100x30\n"
    var sent: seq[DevRequest]
    let server = newMcpServer(
      "/tmp/default.sock",
      send = proc(path: string, request: DevRequest, timeoutMs: int): JsonNode =
        sent.add request
        %*{"version": 1, "id": request.id, "ok": true, "result": tree},
    )
    let outline = server.call("merenda_accessibility", %*{"window": "w1"})
    check outline["result"]["content"][0]["text"].getStr() == tree.accessibilityOutline()
    let raw = server.call("merenda_accessibility", %*{"window": "w1", "format": "json"})
    check parseJson(raw["result"]["content"][0]["text"].getStr()) == tree
    check server.call(
      "merenda_accessibility_action", %*{"window": "w1", "element": "e2"}
    )["result"]["isError"].getBool()
    discard server.call(
      "merenda_accessibility_action",
      %*{"window": "w1", "element": "e2", "action": "press"},
    )
    require sent.len == 3
    check sent[2].command == dcAccessibilityAction
    check sent[2].element == "e2"
    check sent[2].action == "press"

  test "screenshots return image content or write the PNG locally":
    let server = newMcpServer(
      "/tmp/default.sock",
      send = proc(path: string, request: DevRequest, timeoutMs: int): JsonNode =
        %*{
          "version": 1,
          "id": request.id,
          "ok": true,
          "result": {
            "mimeType": "image/png",
            "width": 2,
            "scale": 2.0,
            "data": encode("png bytes"),
          },
        },
    )
    let shown = server.call("merenda_screenshot", %*{"window": "w1"})
    let content = shown["result"]["content"]
    check content[0]["type"].getStr() == "image"
    check decode(content[0]["data"].getStr()) == "png bytes"
    check not parseJson(content[1]["text"].getStr()).hasKey("data")
    let output = getTempDir() / "merenda-mcp-test.png"
    defer:
      removeFile(output)
    let saved = server.call("merenda_screenshot", %*{"window": "w1", "output": output})
    check saved["result"]["content"].len == 1
    check readFile(output) == "png bytes"

when defined(merenda.devControl):
  import merenda/nimkit/app/backend

  suite "Development capture delivery":
    test "ordinary render acknowledgements cannot replace captured pixels":
      let queue = newThreadHostEventQueue()
      queue.post(
        ThreadHostEvent(
          kind: theRendered,
          renderId: 1,
          capture: RenderCapture(id: 7, png: "owned pixels"),
        )
      )
      queue.post(ThreadHostEvent(kind: theRendered, renderId: 2))
      var event: ThreadHostEvent
      require queue.poll(event)
      check event.renderId == 1
      check event.capture.png == "owned pixels"
      require queue.poll(event)
      check event.renderId == 2
      check not queue.poll(event)
