## Opt in with MERENDA_IOS_SIMULATOR=<simulator UDID> on an Xcode host.
when defined(macosx) and not defined(ios):
  import std/[base64, json, monotimes, os, osproc, strutils, times, unittest]
  import pixie
  import merenda/nimkit/devcontrol/mcp

  proc call(server: McpServer, tool: string, args: JsonNode): JsonNode =
    let reply = server.handleMcpRequest(
      %*{
        "jsonrpc": "2.0",
        "id": 1,
        "method": "tools/call",
        "params": {"name": "merenda_" & tool, "arguments": args},
      }
    )
    if reply.hasKey("error") or reply{"result", "isError"}.getBool():
      raise newException(IOError, $reply)
    reply["result"]["content"][0]

  proc query(server: McpServer, tool: string, args: JsonNode): JsonNode =
    parseJson(server.call(tool, args)["text"].getStr())

  proc readyWindow(server: McpServer, pid: int): JsonNode =
    let deadline = getMonoTime() + initDuration(seconds = 60)
    while getMonoTime() < deadline:
      for app in server.query("apps", newJObject())["apps"]:
        if app["pid"].getInt() == pid and app["running"].getBool():
          try:
            let windows = server.query("windows", %*{"pid": pid})["windows"]
            if windows.len == 1 and windows[0]["nativeReady"].getBool():
              return windows[0]
          except IOError:
            # The socket may appear before the first display-link callback.
            discard
      sleep(10)

  let simulator = getEnv("MERENDA_IOS_SIMULATOR")
  if simulator.len > 0:
    suite "NimKit iOS simulator":
      test "UIKit drives a scaled Metal scene and dispatches input":
        const root = currentSourcePath().parentDir().parentDir().parentDir()
        let launch = execCmdEx(
          "tools/ios.sh --dev-control --simulator " & simulator.quoteShell(),
          workingDir = root,
        )
        if launch.exitCode != 0:
          checkpoint launch.output
        require launch.exitCode == 0
        let
          lastLine = launch.output.strip().splitLines()[^1]
          bundle = lastLine.split(": ")[0]
        require bundle == "org.merenda.example"
        defer:
          let developer =
            getEnv("DEVELOPER_DIR", "/Applications/Xcode.app/Contents/Developer")
          check execShellCmd(
            "DEVELOPER_DIR=" & developer.quoteShell() & " xcrun simctl terminate " &
              simulator.quoteShell() & " " & bundle.quoteShell()
          ) == 0

        let
          pid = parseInt(lastLine.split(": ")[1])
          server = newMcpServer()
          window = server.readyWindow(pid)
        require not window.isNil
        let
          id = window["id"].getStr()
          scale = window["scale"].getFloat()
          args = %*{"pid": pid, "window": id, "format": "json"}
          tree = server.query("accessibility", args)
          frame = server.call("screenshot", %*{"pid": pid, "window": id})
          image = decodeImage(decode(frame["data"].getStr()))
        check window["title"].getStr() == "Tally"
        check scale >= 1
        check image.width.float == window["width"].getFloat() * scale
        check image.height.float == window["height"].getFloat() * scale
        # Tally's solid root fill extends into both safe areas. A bad Metal
        # clear-color binding left transparent black strips at these edges.
        let background = image[1, image.height div 2]
        check background.a == 255
        check image[1, 1] == background
        check image[1, image.height - 2] == background

        var add, field: JsonNode
        for item in tree["elements"]:
          if item["role"].getStr() == "textField":
            field = item["frame"]
          elif item["label"].getStr() == "Add":
            add = item["frame"]
        require not add.isNil and not field.isNil
        check add[3].getFloat() >= 44
        check field[3].getFloat() >= 44

        proc click(frame: JsonNode): bool =
          let
            x = frame[0].getFloat() + frame[2].getFloat() / 2
            y = frame[1].getFloat() + frame[3].getFloat() / 2
          server.query(
            "pointer", %*{"pid": pid, "window": id, "action": "click", "x": x, "y": y}
          )["handled"].getBool()

        require click(add)
        check "staticText \"1\"" in
          accessibilityOutline(server.query("accessibility", args))
        require click(field)
        let input = server.query("text", %*{"pid": pid, "window": id, "text": "Steps"})
        check input["handled"].getBool()
        check "Steps" in accessibilityOutline(server.query("accessibility", args))
        let enter = server.query(
          "key", %*{"pid": pid, "window": id, "action": "press", "key": "enter"}
        )
        check enter["handled"].getBool()
        let committed = accessibilityOutline(server.query("accessibility", args))
        check "Steps" in committed
        check "textArea" notin committed
