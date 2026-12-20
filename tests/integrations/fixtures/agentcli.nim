## Run the test binary as a local coding client, before the suites start.
import std/[base64, json, monotimes, os, sha1, strutils, times]

proc upgrade() =
  var key: string
  while true:
    let line = stdin.readLine()
    if line.len == 0:
      break
    if line.startsWith("Sec-WebSocket-Key: "):
      key = line.split(' ')[1]
  let accept =
    encode(Sha1Digest(secureHash(key & "258EAFA5-E914-47DA-95CA-C5AB0DC85B11")))
  stdout.write "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: " &
    accept & "\r\n\r\n"
  stdout.flushFile()

proc readMessage(shared: bool): JsonNode =
  if not shared:
    return parseJson(stdin.readLine())
  doAssert stdin.readChar() == char(129)
  var size = stdin.readChar().ord - 128
  if size >= 126:
    let width = (if size == 126: 2 else: 8)
    size = 0
    for _ in 0 ..< width:
      size = size * 256 + stdin.readChar().ord
  var mask: array[4, char]
  for c in mask.mitems:
    c = stdin.readChar()
  var line = newString(size)
  for i in 0 ..< size:
    line[i] = char(stdin.readChar().ord xor mask[i mod 4].ord)
  parseJson(line)

proc emitMessage(node: JsonNode, shared: bool) =
  let line = $node
  if shared:
    stdout.write char(129)
    if line.len >= 126:
      stdout.write char(126), char(line.len shr 8), char(line.len and 255)
    else:
      stdout.write char(line.len)
    stdout.write line
  else:
    echo line
  stdout.flushFile()

proc waitForFile(path: string) =
  let deadline = getMonoTime() + initDuration(seconds = 60)
  while not fileExists(path) and getMonoTime() < deadline:
    sleep(5)
  if not fileExists(path):
    quit(2)

proc interruptClaude(accepted = true, resultFirst = false) =
  let stop = readMessage(false)
  doAssert stop{"request", "subtype"}.getStr() == "interrupt"
  let interrupted = %*{
    "type": "result",
    "subtype": "error_during_execution",
    "is_error": true,
    "terminal_reason": "aborted_streaming",
  }
  if accepted and resultFirst:
    emitMessage(interrupted, false)
  emitMessage(
    %*{
      "type": "control_response",
      "response": {
        "subtype": (if accepted: "success" else: "error"),
        "request_id": stop["request_id"],
        "response": {"still_queued": []},
      },
    },
    false,
  )
  if accepted and not resultFirst:
    emitMessage(interrupted, false)

proc acpFixture() =
  const sessionId = "codex-acp-123"
  var fast = false
  proc reply(request, data: JsonNode) =
    emitMessage(%*{"jsonrpc": "2.0", "id": request["id"], "result": data}, false)

  proc update(event: JsonNode) =
    emitMessage(
      %*{
        "jsonrpc": "2.0",
        "method": "session/update",
        "params": {"sessionId": sessionId, "update": event},
      },
      false,
    )

  proc choices(): JsonNode =
    %*[
      {"id": "fast-mode", "name": "Fast mode", "type": "boolean", "currentValue": fast}
    ]

  while true:
    var request: JsonNode
    try:
      request = readMessage(false)
    except EOFError:
      return
    case request{"method"}.getStr()
    of "initialize":
      reply(
        request,
        %*{
          "protocolVersion": 1,
          "agentCapabilities":
            {"loadSession": true, "sessionCapabilities": {"resume": {}}},
        },
      )
    of "session/new", "session/resume":
      reply(request, %*{"sessionId": sessionId, "configOptions": choices()})
    of "session/set_config_option":
      doAssert request{"params", "configId"}.getStr() == "fast-mode"
      fast = request{"params", "value"}.getBool()
      reply(request, %*{"configOptions": choices()})
    of "session/prompt":
      let prompt = request["params"]["prompt"][0]["text"].getStr()
      if prompt == "hold":
        update(
          %*{
            "sessionUpdate": "agent_message_chunk",
            "content": {"type": "text", "text": "Holding"},
          }
        )
        let control = readMessage(false)
        if control{"method"}.getStr() == "session/prompt":
          reply(request, %*{"stopReason": "end_turn"})
          update(
            %*{
              "sessionUpdate": "agent_message_chunk",
              "content": {"type": "text", "text": "Steered"},
            }
          )
          doAssert readMessage(false){"method"}.getStr() == "session/cancel"
          reply(control, %*{"stopReason": "cancelled"})
        else:
          doAssert control{"method"}.getStr() == "session/cancel"
          reply(request, %*{"stopReason": "cancelled"})
      else:
        doAssert fast
        let tool = %*{
          "toolCallId": "write",
          "title": "Write source.txt",
          "kind": "edit",
          "status": "in_progress",
        }
        tool["sessionUpdate"] = %"tool_call"
        update(tool)
        emitMessage(
          %*{
            "jsonrpc": "2.0",
            "id": 80,
            "method": "session/request_permission",
            "params": {
              "sessionId": sessionId,
              "toolCall": tool,
              "options": [
                {"optionId": "allow", "name": "Allow", "kind": "allow_once"},
                {"optionId": "deny", "name": "Deny", "kind": "reject_once"},
              ],
            },
          },
          false,
        )
        let decision = readMessage(false)
        doAssert decision{"result", "outcome", "optionId"}.getStr() == "allow"
        update(
          %*{
            "sessionUpdate": "tool_call_update",
            "toolCallId": "write",
            "status": "completed",
            "content": [
              {
                "type": "diff",
                "path": "source.txt",
                "oldText": "before\n",
                "newText": "after\n",
              }
            ],
          }
        )
        update(
          %*{
            "sessionUpdate": "agent_message_chunk",
            "content": {"type": "text", "text": "ACP result"},
          }
        )
        let folder = getEnv("CODEX_HOME") / "sessions"
        createDir(folder)
        let output = open(folder / "acp.jsonl", fmWrite)
        output.writeLine $(
          %*{
            "type": "session_meta", "payload": {"id": sessionId, "cwd": getCurrentDir()}
          }
        )
        for item in [
          %*{"type": "UserMessage", "content": [{"type": "text", "text": prompt}]},
          %*{
            "type": "AgentMessage", "content": [{"type": "text", "text": "ACP result"}]
          },
        ]:
          output.writeLine $(
            %*{
              "timestamp": now().utc().format("yyyy-MM-dd'T'HH:mm:ss'Z'"),
              "type": "event_msg",
              "payload":
                {"type": "item_completed", "turn_id": "recorded-acp-turn", "item": item},
            }
          )
        output.close()
        reply(request, %*{"stopReason": "end_turn"})
    else:
      quit(2)

if paramCount() == 0 and fileExists("agent-acp-project"):
  acpFixture()
  quit(0)

if paramCount() >= 1 and paramStr(1) in ["app-server", "-p"] and
    fileExists("agent-test-project"):
  let
    args = commandLineParams()
    project = readFile("agent-test-project")
    codex = args[0] == "app-server"
    shared = "proxy" in args
    home = getEnv((if codex: "CODEX_HOME" else: "CLAUDE_CONFIG_DIR"))
    thread = (if codex: "codex-123" else: "claude-456")
  template send(node: JsonNode) =
    emitMessage(node, shared)

  template reply(request: JsonNode, data: JsonNode) =
    send(%*{"id": request["id"], "result": data})

  template notify(name: string, value: JsonNode) =
    send(
      %*{
        "method": name, "params": {"threadId": thread, "turnId": "begin", "item": value}
      }
    )

  var prompt, resume: string
  var turnParams, threadParams = newJObject()
  if codex:
    if shared:
      upgrade()
    let init = readMessage(shared)
    doAssert init["method"].getStr() == "initialize"
    reply(init, %*{})
    doAssert readMessage(shared)["method"].getStr() == "initialized"
    var request = readMessage(shared)
    if request["method"].getStr() in ["config/read", "model/list"]:
      # A catalog probe asks for both and never opens a thread.
      while true:
        let name = "codex-" & request["method"].getStr().replace("/", "-") & ".json"
        if fileExists(name):
          reply(request, parseFile(name))
        else:
          send(%*{"id": request["id"], "error": {"message": "unsupported"}})
        if request["method"].getStr() == "model/list":
          quit(0)
        request = readMessage(shared)
    if request["method"].getStr() in ["turn/steer", "turn/interrupt"]:
      writeFile("control.json", $request)
      if request["method"].getStr() == "turn/steer":
        reply(request, %*{"turnId": "begin"})
      else:
        reply(request, %*{})
      quit(0)
    resume = request{"params", "threadId"}.getStr()
    threadParams = request{"params"}
    if resume.len > 0 and not shared and fileExists("refuse-resume"):
      send(
        %*{
          "id": request["id"],
          "error": {"message": "thread already has an active writer"},
        }
      )
      quit(1)
    reply(request, %*{"thread": {"id": thread}})
    let first = readMessage(shared)
    doAssert first["method"].getStr() == "turn/start"
    turnParams = first["params"]
    prompt = first["params"]["input"][0]["text"].getStr()
    if prompt in ["busy", "already started"]:
      let reason = (
        if prompt == "busy": "thread already has an active turn"
        else: "already has an active writer"
      )
      send(%*{"id": first["id"], "error": {"message": reason}})
      quit(1)
    reply(first, %*{"turn": {"id": "begin"}})
  else:
    let first = readMessage(false)
    if first{"type"}.getStr() == "control_request":
      # A catalog probe sends only `initialize`.
      if not fileExists("claude-models.json"):
        quit(1)
      send(
        %*{
          "type": "control_response",
          "response": {
            "subtype": "success",
            "request_id": first["request_id"],
            "response": {"models": parseFile("claude-models.json")},
          },
        }
      )
      quit(0)
    prompt = first["message"]["content"].getStr()
  writeFile(
    "request.json",
    $(
      %*{
        "args": args,
        "turnParams": turnParams,
        "threadParams": threadParams,
        "prompt": prompt,
        "directory": home,
        "pid": getCurrentProcessId(),
        "resume": resume,
      }
    ),
  )
  if prompt == "fail":
    stderr.write("Please sign in first")
    quit(1)
  if prompt == "report limits":
    let hour = getTime().toUnix() + 3600
    if codex:
      send(
        %*{
          "method": "account/rateLimits/updated",
          "params": {
            "rateLimits": {
              "limitId": "codex",
              "primary":
                {"usedPercent": 18, "windowDurationMins": 300, "resetsAt": hour},
              "secondary": {
                "usedPercent": 6, "windowDurationMins": 10080, "resetsAt": hour + 86400
              },
            }
          },
        }
      )
    else:
      send(
        %*{
          "type": "rate_limit_event",
          "rate_limit_info": {
            "status": "allowed",
            "rateLimitType": "five_hour",
            "utilization": 0.4,
            "resetsAt": hour,
          },
        }
      )
  if prompt == "shell edits":
    writeFile("source.txt", "draft\nnew line\n")
    writeFile("created file.txt", "new file\n")
    removeFile("deleted.txt")
  if codex:
    if prompt == "live diff":
      for text in ["first", "replacement"]:
        send(
          %*{
            "method": "turn/diff/updated",
            "params": {
              "threadId": thread,
              "turnId": "begin",
              "diff":
                "diff --git a/lib.nim b/lib.nim\n--- a/lib.nim\n+++ b/lib.nim\n@@ -1 +1 @@\n-old\n+" &
                text & "\n",
            },
          }
        )
    notify(
      "item/started",
      %*{
        "type": "commandExecution",
        "id": "live",
        "command": "pwd",
        "status": "inProgress",
      },
    )
    notify("item/completed", %*{"type": "agentMessage", "text": "First paragraph"})
    if prompt == "needs approval":
      # The thread had generated 3,800 tokens before this turn.
      send(
        %*{
          "method": "thread/tokenUsage/updated",
          "params": {
            "threadId": thread,
            "turnId": "begin",
            "tokenUsage":
              {"total": {"outputTokens": 5000}, "last": {"outputTokens": 1200}},
          },
        }
      )
      send(
        %*{
          "id": 77,
          "method": "item/commandExecution/requestApproval",
          "params": {
            "threadId": thread,
            "turnId": "begin",
            "itemId": "live",
            "command": "touch approved.txt",
            "reason": "Write outside the sandbox",
            "startedAtMs": 0,
          },
        }
      )
      writeFile("approval.json", $readMessage(shared))
  else:
    echo $(
      %*{
        "type": "system",
        "subtype": "init",
        "session_id": thread,
        "model": (if fileExists("claude-model"): readFile("claude-model")
        else: ""),
      }
    )
    if prompt in ["needs approval", "withdraw approval"]:
      for event in [
        %*{"type": "message_start", "message": {"usage": {"output_tokens": 1}}},
        %*{"type": "message_delta", "usage": {"output_tokens": 700}},
        %*{"type": "message_start", "message": {"usage": {"output_tokens": 500}}},
      ]:
        echo $(%*{"type": "stream_event", "session_id": thread, "event": event})
      echo $(
        %*{
          "type": "control_request",
          "request_id": "perm-1",
          "request": {
            "subtype": "can_use_tool",
            "tool_name": "Bash",
            "display_name": "Bash",
            "input": {"command": "touch approved.txt"},
            "description": "Create a file",
            "permission_suggestions":
              [{"type": "setMode", "mode": "acceptEdits", "destination": "session"}],
            "tool_use_id": "bash-9",
          },
        }
      )
      stdout.flushFile()
      if prompt == "withdraw approval":
        waitForFile("withdraw-approval")
        send(%*{"type": "control_cancel_request", "request_id": "perm-1"})
      else:
        writeFile("approval.json", $readMessage(false))
    if prompt == "use tool":
      echo $(
        %*{
          "type": "assistant",
          "message": {
            "content": [
              {
                "type": "tool_use",
                "id": "bash-1",
                "name": "Bash",
                "input": {"command": "pwd"},
              }
            ]
          },
        }
      )
    # The next block must replace only its own deltas, preserving this UTF-8 prefix.
    echo $(
      %*{
        "type": "assistant",
        "message": {"content": [{"type": "text", "text": "Résumé ✓"}]},
      }
    )
    echo $(
      %*{
        "type": "stream_event",
        "event": {
          "type": "content_block_delta",
          "delta": {"type": "text_delta", "text": "First paragraph"},
        },
      }
    )
  stdout.flushFile()
  if prompt == "interrupt Claude in place":
    interruptClaude(resultFirst = true)
    var line: string
    if stdin.readLine(line):
      writeFile("reused-claude.json", line)
      send(
        %*{
          "type": "assistant",
          "message": {"content": [{"type": "text", "text": "Same process"}]},
        }
      )
      send(%*{"type": "result", "subtype": "success"})
    quit(0)
  if prompt in ["steer this", "reject steer"]:
    let next = readMessage(shared)
    writeFile("control.json", $next)
    if codex:
      if prompt == "reject steer":
        send(%*{"id": next["id"], "error": {"message": "turn changed"}})
      else:
        reply(next, %*{"turnId": "begin"})
        notify(
          "item/completed",
          %*{
            "type": "commandExecution",
            "id": "live",
            "command": "pwd",
            "aggregatedOutput": "folder",
            "exitCode": 0,
          },
        )
        notify("item/completed", %*{"type": "agentMessage", "text": "Adjusted"})
      let stop = readMessage(shared)
      writeFile("interrupt.json", $stop)
      reply(stop, %*{})
      send(
        %*{
          "method": "turn/completed",
          "params":
            {"threadId": thread, "turn": {"id": "begin", "status": "interrupted"}},
        }
      )
      quit(0)
    else:
      # An older result races with the next user message.
      send(
        %*{"type": "result", "subtype": "success", "user_message_uuids": ["earlier"]}
      )
      send(
        %*{"type": "system", "subtype": "init", "user_message_uuids": [next["uuid"]]}
      )
      emitMessage(next, false)
      send(
        %*{
          "type": "assistant",
          "message": {"content": [{"type": "text", "text": "Adjusted"}]},
        }
      )
      interruptClaude()
      quit(0)
  if prompt == "retry":
    interruptClaude(accepted = false)
    var line: string
    discard stdin.readLine(line)
    quit(0)
  if codex and prompt == "spawn helper":
    # A subagent runs as another thread of this app server and outlives the turn.
    send(
      %*{
        "method": "thread/status/changed",
        "params":
          {"threadId": "helper-1", "status": {"type": "active", "activeFlags": []}},
      }
    )
    send(
      %*{
        "method": "turn/started",
        "params": {"threadId": "helper-1", "turn": {"id": "helper-turn"}},
      }
    )
    notify("item/completed", %*{"type": "agentMessage", "text": "Spawned a helper"})
    send(
      %*{
        "method": "turn/completed",
        "params": {"threadId": thread, "turn": {"id": "begin", "status": "completed"}},
      }
    )
    # A follow-up reuses this process without initializing it again.
    let next = readMessage(shared)
    writeFile("reused-codex.json", $next)
    reply(next, %*{"turn": {"id": "second"}})
    send(
      %*{
        "method": "item/completed",
        "params": {
          "threadId": thread,
          "turnId": "second",
          "item": {"type": "agentMessage", "text": "Still here"},
        },
      }
    )
    send(
      %*{
        "method": "turn/completed",
        "params": {"threadId": thread, "turn": {"id": "second", "status": "completed"}},
      }
    )
    waitForFile("helper-finish")
    send(
      %*{
        "method": "turn/completed",
        "params": {"threadId": "helper-1", "turn": {"id": "helper-turn"}},
      }
    )
    send(
      %*{
        "method": "thread/status/changed",
        "params": {"threadId": "helper-1", "status": {"type": "idle"}},
      }
    )
    # The turn's first command kept running in the background until now.
    waitForFile("command-finish")
    notify(
      "item/completed",
      %*{"type": "commandExecution", "id": "live", "command": "pwd", "exitCode": 0},
    )
    var line: string
    while stdin.readLine(line):
      discard
    quit(0)
  waitForFile("agent-finish")
  if codex:
    notify(
      "item/completed",
      %*{
        "type": "commandExecution",
        "id": "live",
        "command": "pwd",
        "aggregatedOutput": "folder",
        "exitCode": 0,
        "status": "completed",
      },
    )
    # Produce a real local transcript with an extra command, so the test
    # distinguishes a refreshed transcript from the provisional reply.
    let folder = home / "sessions"
    createDir(folder)
    let path = folder / "test.jsonl"
    let output = open(path, fmAppend)
    if resume.len == 0:
      output.writeLine $(
        %*{"type": "session_meta", "payload": {"id": thread, "cwd": project}}
      )
    let turn =
      (if prompt in ["shell edits", "live diff"]: "begin"
      else: $getCurrentProcessId())
    for item in [
      %*{"type": "UserMessage", "content": [{"type": "text", "text": prompt}]},
      %*{
        "type": "CommandExecution",
        "id": turn,
        "command": ["pwd"],
        "aggregated_output": "folder",
        "exit_code": 0,
        "status": "completed",
      },
      %*{
        "type": "AgentMessage", "content": [{"type": "Text", "text": "First paragraph"}]
      },
    ]:
      output.writeLine $(
        %*{
          "type": "event_msg",
          "payload": {"type": "item_completed", "turn_id": turn, "item": item},
        }
      )
    output.close()
    send(
      %*{
        "method": "turn/completed",
        "params": {"threadId": thread, "turn": {"id": "begin", "status": "completed"}},
      }
    )
  else:
    echo $(
      %*{
        "type": "assistant",
        "message": {"content": [{"type": "text", "text": "First paragraph, complete."}]},
      }
    )
    if prompt == "use tool":
      echo $(
        %*{
          "type": "user",
          "message": {
            "content":
              [{"type": "tool_result", "tool_use_id": "bash-1", "content": "folder"}]
          },
        }
      )
      echo $(
        %*{
          "type": "assistant",
          "message": {"content": [{"type": "text", "text": "After the command"}]},
        }
      )
    # Omit the final newline to exercise draining on exit.
    stdout.write $(
      %*{"type": "result", "subtype": "success", "result": "First paragraph, complete."}
    )
  quit(0)
